<#
.SYNOPSIS
    Ставит виджет-часы на рабочий стол (скачивает с GitHub и запускает установщик).

.DESCRIPTION
    Скачивает ZIP с https://github.com/Bayan1377/dsh-clock-widget, распаковывает
    в папку пользователя и запускает Install-Clock.ps1: ярлык в автозагрузку +
    виджет на экране. Сторонних программ не нужно, только Windows и PowerShell 5.1.

    Повторный запуск обновляет файлы виджета; личные настройки (settings.json)
    при этом не трогаются.

.PARAMETER Dest
    Куда распаковать. По умолчанию %USERPROFILE%\dsh-clock-widget.

.PARAMETER Uninstall
    Снять автозапуск, закрыть виджет и удалить папку.

.EXAMPLE
    irm https://raw.githubusercontent.com/Bayan1377/dsh-clock-widget/main/install.ps1 | iex

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1 -Uninstall
#>
param(
    [string]$Dest = (Join-Path $env:USERPROFILE 'dsh-clock-widget'),
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$ZipUrl = 'https://codeload.github.com/Bayan1377/dsh-clock-widget/zip/refs/heads/main'

if ($Uninstall) {
    $installer = Join-Path $Dest 'Install-Clock.ps1'
    if (Test-Path -LiteralPath $installer) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File $installer -Uninstall
    } else {
        Write-Host 'Виджет или его установщик не найден — снимаю только папку.' -ForegroundColor Yellow
    }
    if (Test-Path -LiteralPath $Dest) { Remove-Item -LiteralPath $Dest -Recurse -Force }
    Write-Host "Виджет удалён: $Dest" -ForegroundColor Green
    return
}

Write-Host "Скачиваю виджет с GitHub..." -ForegroundColor Cyan
$tmp = Join-Path $env:TEMP ('dsh-clock-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $tmp | Out-Null

try {
    $zip = Join-Path $tmp 'clock.zip'
    Invoke-WebRequest -UseBasicParsing -Uri $ZipUrl -OutFile $zip -TimeoutSec 60
    Expand-Archive -LiteralPath $zip -DestinationPath $tmp -Force

    $inner = Get-ChildItem -LiteralPath $tmp -Directory | Select-Object -First 1
    if (-not $inner) { throw 'В архиве с GitHub нет папки виджета.' }
    if (-not (Test-Path -LiteralPath (Join-Path $inner.FullName 'Install-Clock.ps1'))) {
        throw 'В архиве нет Install-Clock.ps1 — скачался не тот файл.'
    }

    New-Item -ItemType Directory -Force -Path $Dest | Out-Null
    Copy-Item -Path (Join-Path $inner.FullName '*') -Destination $Dest -Recurse -Force
    Write-Host "Файлы виджета: $Dest" -ForegroundColor DarkGray
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Set-Location -LiteralPath $Dest
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Dest 'Install-Clock.ps1')

Write-Host 'Готово. Виджет можно перетаскивать мышью, правый клик — меню (город, размер, автозапуск).' -ForegroundColor Green
Write-Host "Снять: powershell -NoProfile -ExecutionPolicy Bypass -File `"$Dest\install.ps1`" -Uninstall" -ForegroundColor DarkGray
