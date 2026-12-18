#Requires -Version 7.0
$ErrorActionPreference = 'Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or !$IsWindows) {
    throw '安装测试仅在 GitHub 托管的 Windows 运行器上执行。'
}
$version = (Get-Content -LiteralPath 'apps/windows/VERSION' -Raw).Trim()
$installer = "dist/kiki-v$version-windows-x64-setup.exe"
$directory = Join-Path $env:LOCALAPPDATA 'Programs/kiki'
$shortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'kiki.lnk'
$registry = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\kiki'

# 只在一次性 Windows 运行器上执行，不修改开发人员的安装或配置。
if ((Test-Path $directory) -or (Test-Path $shortcut) -or (Test-Path $registry)) {
    throw '安装测试需要干净的 GitHub 托管运行器。'
}

function Invoke-SilentSetup([string]$Path) {
    $process = Start-Process -FilePath $Path -ArgumentList '/S' -Wait -PassThru
    if ($process.ExitCode -ne 0) {
        throw "$Path 退出码为 $($process.ExitCode)。"
    }
}

$expected = (Get-FileHash 'target/x86_64-pc-windows-msvc/release/kiki.exe').Hash
foreach ($operation in '首次安装', '覆盖安装') {
    Invoke-SilentSetup $installer
    if ((Get-FileHash "$directory/kiki.exe").Hash -ne $expected -or
        (Get-ItemPropertyValue $registry DisplayVersion) -cne $version -or
        !(Test-Path $shortcut) -or !(Test-Path "$directory/README.txt") -or
        !(Test-Path "$directory/LICENSE.txt")) {
        throw "$operation 后的文件或版本不符。"
    }
}
Invoke-SilentSetup "$directory/Uninstall.exe"
if ((Test-Path $directory) -or (Test-Path $shortcut) -or (Test-Path $registry)) {
    throw '卸载后仍有安装文件、快捷方式或卸载项。'
}
