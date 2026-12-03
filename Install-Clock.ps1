<#
.SYNOPSIS
    Установка виджета-часов: автозапуск при входе и запуск прямо сейчас.

.DESCRIPTION
    Ставит ярлык в автозагрузку, запускает виджет без окна консоли.
    Повторный запуск ничего не ломает: второй экземпляр молча выходит.

.PARAMETER Uninstall
    Снять автозапуск и закрыть виджет.

.PARAMETER NoStart
    Только поставить автозапуск, сейчас не запускать.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File Install-Clock.ps1
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File Install-Clock.ps1 -Uninstall
#>
param(
    [switch]$Uninstall,
    [switch]$NoStart
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:ClockRoot = $Root
. (Join-Path $Root 'ClockCommon.ps1')

try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

if ($Uninstall) {
    $stopped = Stop-ClockWidget
    $hadShortcut = Test-ClockAutostart
    Set-ClockAutostart -Enable $false

    if (-not $stopped) {
        Write-Host 'Виджет не закрылся (процесс ещё жив) — проверьте вручную, PID в clock.pid.' -ForegroundColor Red
    } elseif ($hadShortcut) {
        Write-Host 'Виджет-часы: закрыт, из автозагрузки убран.' -ForegroundColor Yellow
    } else {
        Write-Host 'Виджет-часы: закрыт (автозапуска не было).' -ForegroundColor Yellow
    }
    return
}

Set-ClockAutostart -Enable $true
Write-Host ('Автозапуск при входе: ' + $script:ClockShortcut) -ForegroundColor DarkGray

if ($NoStart) { return }

$existing = Get-ClockWidgetProcess
if ($existing) {
    Write-Host ('Виджет уже работает: PID ' + $existing.Id) -ForegroundColor Yellow
    return
}

Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\wscript.exe') `
    -ArgumentList ('//B //Nologo "' + $script:ClockLauncher + '"') -WorkingDirectory $Root

# Старт включает Add-Type (компиляция C#) — на холодной машине это дольше секунды,
# поэтому ждём до 15 с, а не фиксированные 1,8 с.
$deadline = (Get-Date).AddSeconds(15)
$p = $null
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 400
    $p = Get-ClockWidgetProcess
    if ($p) { break }
}

if ($p) {
    Write-Host ('Виджет запущен: PID ' + $p.Id) -ForegroundColor Green
} else {
    Write-Host 'Виджет не поднялся. Причина — в clock-error.log в папке виджета.' -ForegroundColor Red
}
