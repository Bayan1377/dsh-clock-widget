# Общие функции виджета-часов.
# Подключается через dot-source ПОСЛЕ того, как вызывающий скрипт задал $script:ClockRoot.

if (-not $script:ClockRoot) {
    throw 'ClockCommon.ps1: сначала задайте $script:ClockRoot (папку виджета)'
}

$script:ClockRoot     = (Resolve-Path -LiteralPath $script:ClockRoot).Path
$script:ClockSettings = Join-Path $script:ClockRoot 'settings.json'
$script:ClockPid      = Join-Path $script:ClockRoot 'clock.pid'
$script:ClockLauncher = Join-Path $script:ClockRoot 'start-clock.vbs'
$script:ClockScript   = Join-Path $script:ClockRoot 'ClockWidget.ps1'
$script:ClockErrorLog = Join-Path $script:ClockRoot 'clock-error.log'
$script:ClockShortcut = Join-Path ([Environment]::GetFolderPath('Startup')) 'DSH Часы.lnk'

# Единая точка записи ошибок: без неё сбой выглядит как «виджет забыл настройки».
function Write-ClockLog([string]$text) {
    try {
        $line = '{0}  {1}' -f (Get-Date -Format 's'), $text
        Add-Content -LiteralPath $script:ClockErrorLog -Value $line -ErrorAction SilentlyContinue
    } catch { }
}

function Set-ClockAutostart {
    param([bool]$Enable)

    if ($Enable) {
        $ws = New-Object -ComObject WScript.Shell
        $lnk = $null
        try {
            $lnk = $ws.CreateShortcut($script:ClockShortcut)
            $lnk.TargetPath = Join-Path $env:SystemRoot 'System32\wscript.exe'
            $lnk.Arguments = '//B //Nologo "' + $script:ClockLauncher + '"'
            $lnk.WorkingDirectory = $script:ClockRoot
            $lnk.Description = 'Виджет-часы на рабочем столе'
            $lnk.Save()
        } finally {
            if ($lnk) { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($lnk) }
            [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($ws)
        }
    } elseif (Test-Path -LiteralPath $script:ClockShortcut) {
        Remove-Item -LiteralPath $script:ClockShortcut -Force
    }
}

function Test-ClockAutostart {
    return (Test-Path -LiteralPath $script:ClockShortcut)
}

# В файле лежит "<PID>|<тики старта процесса>". Проверка по времени старта не даёт
# убить чужой powershell, которому достался переиспользованный PID. Поиск процесса
# по командной строке не используется: текст команды попадает в собственный процесс.
function Get-ClockWidgetProcess {
    if (-not (Test-Path -LiteralPath $script:ClockPid)) { return $null }

    $raw = [string](Get-Content -LiteralPath $script:ClockPid -Raw -ErrorAction SilentlyContinue)
    if (-not $raw) { return $null }
    $parts = $raw.Trim().Split('|')
    if ($parts.Count -lt 2) { return $null }

    $procId = 0
    $ticks = [long]0
    if (-not [int]::TryParse($parts[0], [ref]$procId)) { return $null }
    if (-not [long]::TryParse($parts[1], [ref]$ticks)) { return $null }

    $p = Get-Process -Id $procId -ErrorAction SilentlyContinue
    if (-not $p) { return $null }

    $startTicks = [long]0
    try { $startTicks = $p.StartTime.Ticks } catch { return $null }
    if ($startTicks -ne $ticks) { return $null }

    # Точечная проверка по уже известному PID — безопасна, в отличие от фильтра по списку процессов.
    try {
        $info = Get-CimInstance Win32_Process -Filter ("ProcessId=$procId") -ErrorAction Stop
        if ($info -and $info.CommandLine -and ($info.CommandLine -notlike '*ClockWidget.ps1*')) { return $null }
    } catch { }

    return $p
}

# Возвращает $true, если виджета после вызова не осталось.
function Stop-ClockWidget {
    $p = Get-ClockWidgetProcess
    if (-not $p) {
        Remove-Item -LiteralPath $script:ClockPid -Force -ErrorAction SilentlyContinue
        return $true
    }

    Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
    for ($i = 0; $i -lt 20; $i++) {
        Start-Sleep -Milliseconds 150
        if (-not (Get-Process -Id $p.Id -ErrorAction SilentlyContinue)) { break }
    }

    $alive = [bool](Get-Process -Id $p.Id -ErrorAction SilentlyContinue)
    if (-not $alive) { Remove-Item -LiteralPath $script:ClockPid -Force -ErrorAction SilentlyContinue }
    else { Write-ClockLog ('не удалось остановить виджет PID ' + $p.Id) }
    return (-not $alive)
}
