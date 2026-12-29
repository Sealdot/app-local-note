#requires -Version 7.4
[CmdletBinding()]
param(
    [string] $Output,
    [string] $OfflineFeed,
    [switch] $Package,
    [switch] $AlsoFrameworkDependent
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (-not $IsWindows -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64') {
    throw 'Use a Windows x64 host.'
}
if (!$Output) { $Output = Join-Path $PSScriptRoot "artifacts/$([guid]::NewGuid().ToString('N'))" }
if (![IO.Path]::IsPathFullyQualified($Output) -or (Test-Path -LiteralPath $Output)) {
    throw 'Choose a new absolute output directory.'
}
$Output = [IO.Directory]::CreateDirectory($Output).FullName
$utf8 = [Text.UTF8Encoding]::new($false)
function Invoke-LocalDotnet {
    & dotnet @args
    if ($LASTEXITCODE) { throw "dotnet failed ($LASTEXITCODE)" }
}
# Reuse the original 32, 64, 128 and 256 px PNG payloads in the repository's ICNS file.
function New-LocalNoteIcon {
    $bytes = [IO.File]::ReadAllBytes((Join-Path $PSScriptRoot '../Resources/AppIcon.icns'))
    $parts = [ordered]@{}
    for ($i=8; $i -lt $bytes.Length; $i+=$n) {
        $n = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($bytes,$i+4))
        if ($n -lt 8 -or $i+$n -gt $bytes.Length) { throw 'Invalid icon length' }
        $kind = [Text.Encoding]::ASCII.GetString($bytes,$i,4)
        if ($kind -in 'ic11','ic12','ic07','ic08') {
            $px = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($bytes,$i+24))
            $parts["$px"] = [byte[]]$bytes[($i+8)..($i+$n-1)]
        }
    }
    $dir = [IO.Directory]::CreateDirectory((Join-Path $PSScriptRoot 'Desktop/obj'))
    $ico = [IO.BinaryWriter]::new([IO.File]::Create((Join-Path $dir.FullName 'LocalNote.ico')))
    try {
        $ico.Write([byte[]](0,0,1,0,4,0))
        $offset = 70
        foreach ($size in 32,64,128,256) {
            $px = $size % 256
            $ico.Write([byte[]]($px,$px,0,0,1,0,32,0))
            $ico.Write([int]$parts["$size"].Length)
            $ico.Write([int]$offset)
            $offset += $parts["$size"].Length
        }
        foreach ($size in 32,64,128,256) { $ico.Write([byte[]]$parts["$size"]) }
    } finally { $ico.Dispose() }
}
function Get-AssetHash([string] $Path) {
    (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLowerInvariant()
}
function Get-FileInventory([string] $Directory) {
    [string[]]$names = Get-ChildItem -LiteralPath $Directory -File -Force -Recurse | ForEach-Object {
        [IO.Path]::GetRelativePath($Directory, $_.FullName).Replace('\','/')
    }
    [Array]::Sort($names,[StringComparer]::Ordinal)
    foreach ($name in $names) {
        $file = Get-Item -LiteralPath (Join-Path $Directory $name)
        "$(Get-AssetHash $file.FullName)  $($file.Length)  $name"
    }
}
function New-WindowsArchive([string] $Directory, [string] $Name) {
    $zip = Join-Path $Output "$Name.zip"
    $manifest = Join-Path $Output "$Name.files.sha256"
    $rows = @(Get-FileInventory $Directory)
    [IO.File]::WriteAllText($manifest,($rows -join "`n")+"`n",$utf8)
    $archive = [IO.Compression.ZipFile]::Open($zip,'Create')
    try {
        foreach ($row in $rows) {
            $nameInZip = ($row -split '  ',3)[2]
            $entry = $archive.CreateEntry($nameInZip,[IO.Compression.CompressionLevel]::Optimal)
            $entry.LastWriteTime = [DateTimeOffset]::new(2000,1,1,0,0,0,[TimeSpan]::Zero)
            $entry.ExternalAttributes = 0
            $source = [IO.File]::OpenRead((Join-Path $Directory $nameInZip))
            $dest = $entry.Open()
            try { $source.CopyTo($dest) } finally { $source.Dispose(); $dest.Dispose() }
        }
    } finally { $archive.Dispose() }
    [IO.File]::WriteAllText("$zip.sha256","$(Get-AssetHash $zip)  $Name.zip`n",$utf8)
    $extract = Join-Path $Output "验证 解压/$Name"
    [IO.Compression.ZipFile]::ExtractToDirectory($zip,$extract)
    $after = @(Get-FileInventory $extract)
    if (($after -join "`n") -cne ($rows -join "`n")) { throw 'Extracted file mismatch' }
    Write-Host "$Name.zip  $((Get-Item -LiteralPath $zip).Length) bytes  $(Get-AssetHash $zip)"
    Write-Host "$Name.files.sha256  $($after.Count) entries  $(Get-AssetHash $manifest)"
    $after | Where-Object { $_ -match '  LocalNote(\.Core)?\.(exe|dll)$' } | Write-Host
    Invoke-LocalDotnet $tests (Join-Path $Output "验收 数据/$Name") (Join-Path $extract 'LocalNote.exe')
}

Push-Location -LiteralPath $PSScriptRoot
try {
    $sdk = (& dotnet --version)
    if ($sdk -ne '10.0.405') { throw "For this build use .NET SDK 10.0.405 (found $sdk)" }
    $common = @('-c','Release','-m:1','--disable-build-servers','-p:UseSharedCompilation=false')
    if ($OfflineFeed) { $common += @('--source',$OfflineFeed) }
    New-LocalNoteIcon
    Invoke-LocalDotnet build Tests/LocalNote.Tests.csproj @common
    $tests = Join-Path $PSScriptRoot 'Tests/bin/Release/net10.0-windows/LocalNote.Tests.dll'
    if (!$Package) {
        Invoke-LocalDotnet $tests (Join-Path $Output '验证 数据')
    } else {
        $version = ([xml](Get-Content -LiteralPath 'Directory.Build.props' -Raw)).Project.PropertyGroup.Version
        $modes = @('self-contained')
        if ($AlsoFrameworkDependent) { $modes += 'framework-dependent' }
        foreach ($mode in $modes) {
            $self = ($mode -eq 'self-contained').ToString().ToLowerInvariant()
            $name = "LocalNote-Windows-$version-win-x64"
            if ($mode -eq 'framework-dependent') { $name += '-framework' }
            $stage = Join-Path $Output "stage/$mode"
            Invoke-LocalDotnet publish Desktop/LocalNote.csproj -r win-x64 --self-contained $self -o $stage @common
            foreach ($doc in @{'../LICENSE'='LICENSE.txt'; 'INSTALL.md'='INSTALL.md'}.GetEnumerator()) {
                $body = (Get-Content -LiteralPath $doc.Key -Raw -Encoding utf8).ReplaceLineEndings("`n")
                [IO.File]::WriteAllText((Join-Path $stage $doc.Value),$body,$utf8)
            }
            if ($mode -eq 'self-contained') {
                $assets = Get-Content Desktop/obj/project.assets.json -Raw | ConvertFrom-Json -AsHashtable
                foreach ($pack in 'netcore','windowsdesktop') {
                    $runtime = "microsoft.$pack.app.runtime.win-x64/10.0.16"
                    $paths = @($assets.packageFolders.Keys | ForEach-Object { Join-Path $_ $runtime } |
                        Where-Object { Test-Path -LiteralPath $_ })
                    if (!$paths.Count) { throw "Missing runtime notices for $pack" }
                    $notices = Get-ChildItem -LiteralPath $paths[0] -File |
                        Where-Object { $_.Name -match '^(LICENSE(\.TXT)?|THIRD-PARTY-NOTICES\.TXT)$' }
                    foreach ($notice in $notices) {
                        Copy-Item -LiteralPath $notice.FullName -Destination (Join-Path $stage "$pack-$($notice.Name)")
                    }
                }
            }
            New-WindowsArchive $stage $name
        }
    }
    Write-Host "Verified output $Output"
} finally { Pop-Location }
