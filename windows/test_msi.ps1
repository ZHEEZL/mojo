param(
    [Parameter(Mandatory)][string]$Msi,
    [string]$PreviousMsi,
    [string]$ExpectedSetup,
    [string]$ExpectedCompiler,
    [string]$ExpectedZip
)

$ErrorActionPreference = 'Stop'
$package = (Resolve-Path -LiteralPath $Msi).Path
if ($ExpectedSetup) {
    $setup = [Reflection.Assembly]::LoadFile((Resolve-Path -LiteralPath $ExpectedSetup).Path)
    $stream = $setup.GetManifestResourceStream('package.msi')
    if (!$stream) { throw 'MojoSetup.exe is missing its embedded MSI' }
    try {
        if ((Get-FileHash -InputStream $stream).Hash -ne (Get-FileHash -LiteralPath $package).Hash) {
            throw 'MojoSetup.exe contains a different MSI'
        }
    } finally { $stream.Dispose() }
    Write-Output 'Embedded MSI matches installer'
}
$key = 'HKCU:\Software\MojoWindowsDev'
$shortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'Mojo Windows Dev.lnk'
$default = Join-Path $env:LOCALAPPDATA 'Programs\MojoWindowsDev'
$installer = New-Object -ComObject WindowsInstaller.Installer
function Get-MojoProduct {
    $installer.RelatedProducts('{6BD47D54-27EC-475B-8C3F-37558DC967F9}')
}
if ((Test-Path $key) -or (Test-Path $shortcut) -or (Test-Path $default) -or (Get-MojoProduct)) {
    throw 'Test requires a profile without Mojo Windows Dev installed.'
}

$root = Join-Path $PSScriptRoot "out\MSI test! $([char]0x416) $([guid]::NewGuid())"
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
$machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
$marker = Join-Path $root 'user-file.txt'
function Invoke-MojoInstaller([string]$Action, [string]$File, [string]$Log) {
    $argsMsi = "/$Action `"$File`" /qn /norestart /L*v `"$PSScriptRoot\out\$Log.log`""
    if ($Action -eq 'i' -and !$installed) { $argsMsi += " INSTALLFOLDER=`"$root`"" }
    $process = Start-Process msiexec.exe -ArgumentList $argsMsi -Wait -PassThru -WindowStyle Hidden
    if ($process.ExitCode) { throw "$Log failed ($($process.ExitCode)). See windows/out/$Log.log" }
    Write-Output "$Log passed"
}

$installed = $null
try {
    if ($PreviousMsi) {
        $previous = (Resolve-Path -LiteralPath $PreviousMsi).Path
        Invoke-MojoInstaller i $previous msi-previous
        $installed = $previous
        Set-Content -LiteralPath $marker -Value 'preserve'
    }
    Invoke-MojoInstaller i $package msi-install
    $installed = $package
    if (!$PreviousMsi) { Set-Content -LiteralPath $marker -Value 'preserve' }
    if ((Get-Content -LiteralPath $marker) -ne 'preserve') { throw 'User file lost during upgrade' }
    if ($ExpectedCompiler) {
        $staged = Split-Path -Parent (Resolve-Path -LiteralPath $ExpectedCompiler).Path
        foreach ($name in 'mojo.exe', 'std.mojoc') {
            if ((Get-FileHash -LiteralPath "$root/out/native/$name").Hash -ne
                (Get-FileHash -LiteralPath "$staged/$name").Hash) {
                throw "Installed $name does not match the staged build"
            }
        }
    }
    if ($ExpectedZip) {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $ExpectedZip).Path)
        try {
            foreach ($entry in $zip.Entries) {
                $stream = $entry.Open()
                try {
                    $actual = Get-FileHash -LiteralPath (Join-Path $root $entry.FullName)
                    if ($actual.Hash -ne (Get-FileHash -InputStream $stream).Hash) {
                        throw "Installed file mismatch: $($entry.FullName)"
                    }
                } finally { $stream.Dispose() }
            }
            Write-Output "Verified $($zip.Entries.Count) installed files against ZIP"
        } finally { $zip.Dispose() }
    }
    $info = Get-ItemProperty $key
    $registered = @(Get-MojoProduct)
    Write-Output "Registered $registered in $($info.Location)"
    if ($info.Location.TrimEnd('\') -ne $root -or $registered.Count -ne 1 -or
        $installer.ProductInfo($registered[0], 'VersionString') -ne $info.Compiler -or
        [Environment]::GetEnvironmentVariable('Path', 'User') -cne $userPath -or
        [Environment]::GetEnvironmentVariable('Path', 'Machine') -cne $machinePath) {
        throw 'Unexpected installation location or product registration'
    }
    # WScript.Shell converts the working directory through the ANSI code page,
    # replacing Ж with '?' on English runners. Read the Unicode shell link.
    $shell = New-Object -ComObject Shell.Application
    $folder = $shell.Namespace((Split-Path -Parent $shortcut))
    $item = $folder.ParseName((Split-Path -Leaf $shortcut))
    if (!$item -or !$item.IsLink) { throw "Missing Start Menu shortcut: $shortcut" }
    $workingDir = $item.GetLink.WorkingDirectory.TrimEnd('\')
    if ($workingDir -ne $root) {
        throw "Wrong shortcut working directory: expected '$root', got '$workingDir'"
    }
    Push-Location $root
    try {
        & ./mojo.cmd --version
        if ($LASTEXITCODE) { throw 'Compiler failed to start' }
        $result = & ./mojo.cmd run hello.mojo
        if ($LASTEXITCODE -or "$result" -cne 'Hello, Mojo!') { throw 'JIT failed' }
        & ./mojo.cmd build hello.mojo -o out/native/hello.exe
        if ($LASTEXITCODE) { throw 'Compilation failed' }
        $result = & ./out/native/hello.exe
        if ($LASTEXITCODE -or "$result" -cne 'Hello, Mojo!') { throw 'Executable failed' }
        Remove-Item -LiteralPath ./out/native/hello.exe
        Write-Output 'Installed JIT and executable passed'
    } finally { Pop-Location }
} finally {
    if ($installed) { Invoke-MojoInstaller x $installed msi-uninstall }
}
if ((Test-Path $shortcut) -or (Test-Path $key) -or (Get-MojoProduct) -or
    [Environment]::GetEnvironmentVariable('Path', 'User') -cne $userPath -or
    [Environment]::GetEnvironmentVariable('Path', 'Machine') -cne $machinePath -or
    (Get-Content -LiteralPath $marker) -ne 'preserve' -or
    @(Get-ChildItem -LiteralPath $root -Force).Count -ne 1) {
    throw 'Incomplete removal or user file lost'
}
Remove-Item -LiteralPath $marker
# A Windows file handle can outlive the uninstall. Retry only sharing
# violations on the empty test directory, never remove leftover files.
for ($attempt = 0; ; $attempt++) {
    try {
        [IO.Directory]::Delete($root)
        break
    } catch [IO.IOException] {
        if (($_.Exception.GetBaseException().HResult -band 0xffff) -ne 32) { throw }
        if ($attempt -ge 40) {
            if (@(Get-ChildItem -LiteralPath $root -Force).Count) { throw }
            Write-Warning "Empty test directory still in use: $root"
            break
        }
        Start-Sleep -Milliseconds 250
    }
}
Write-Output 'Removal and user data preservation passed'
