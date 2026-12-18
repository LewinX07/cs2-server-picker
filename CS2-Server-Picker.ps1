# CS2 Server Picker — блокирует выбранные датацентры CS2 через брандмауэр Windows
# Запуск: двойной клик по Start.bat (сам попросит права администратора)

$Group  = 'CS2ServerPicker'
$Prefix = 'CS2Picker_'
$Url    = 'https://api.steampowered.com/ISteamApps/GetSDRConfig/v1/?appid=730'

# --- права администратора ---
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit
}

try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$Host.UI.RawUI.WindowTitle = 'CS2 Server Picker'

function Get-Pops {
    Write-Host 'Загружаю список серверов Valve...' -ForegroundColor Cyan
    $cfg = Invoke-RestMethod -Uri $Url -UseBasicParsing
    $list = foreach ($p in $cfg.pops.PSObject.Properties) {
        $ips = @($p.Value.relays | ForEach-Object { $_.ipv4 } | Where-Object { $_ })
        if ($ips.Count -gt 0) {
            $name = $p.Value.desc
            if (-not $name) { $name = $p.Name }
            [pscustomobject]@{ Code = $p.Name; Name = $name; Ips = $ips; Ping = $null }
        }
    }
    @($list | Sort-Object Name)
}

function Get-BlockedCodes {
    $rules = Get-NetFirewallRule -Group $Group -ErrorAction SilentlyContinue
    @($rules | ForEach-Object { $_.DisplayName.Replace($Prefix, '') } | Select-Object -Unique)
}

function Measure-Pings($pops) {
    Write-Host 'Замеряю пинг...' -ForegroundColor Cyan
    $jobs = foreach ($p in $pops) {
        $pinger = New-Object System.Net.NetworkInformation.Ping
        [pscustomobject]@{ Pop = $p; Task = $pinger.SendPingAsync($p.Ips[0], 1000) }
    }
    foreach ($j in $jobs) {
        try {
            $j.Task.Wait(2000) | Out-Null
            $r = $j.Task.Result
            if ($r -and $r.Status -eq 'Success') { $j.Pop.Ping = [int]$r.RoundtripTime } else { $j.Pop.Ping = $null }
        } catch { $j.Pop.Ping = $null }
    }
}

function Block-Pop($p) {
    New-NetFirewallRule -DisplayName ($Prefix + $p.Code) -Group $Group `
        -Direction Outbound -Action Block -RemoteAddress $p.Ips -Profile Any | Out-Null
}

function Unblock-Pop($code) {
    Remove-NetFirewallRule -DisplayName ($Prefix + $code) -ErrorAction SilentlyContinue
}

# --- проверка брандмауэра ---
$fwOff = Get-NetFirewallProfile | Where-Object { -not $_.Enabled }
if ($fwOff) {
    Write-Host "ВНИМАНИЕ: брандмауэр выключен для профилей: $($fwOff.Name -join ', '). Без него блокировка не работает." -ForegroundColor Yellow
    Read-Host 'Enter — продолжить'
}

try { $pops = Get-Pops } catch {
    Write-Host "Не удалось скачать список серверов: $($_.Exception.Message)" -ForegroundColor Red
    Read-Host 'Enter — выход'; exit
}
Measure-Pings $pops

while ($true) {
    Clear-Host
    $blocked = Get-BlockedCodes
    Write-Host '=== CS2 Server Picker ===' -ForegroundColor Green
    Write-Host ''
    for ($i = 0; $i -lt $pops.Count; $i++) {
        $p = $pops[$i]
        $isBlocked = $blocked -contains $p.Code
        if ($isBlocked) { $ping = 'БЛОК' } elseif ($p.Ping -ne $null) { $ping = "$($p.Ping) ms" } else { $ping = '—' }
        $line = '{0,3}. {1,-6} {2,-38} {3,8}' -f ($i + 1), $p.Code, $p.Name, $ping
        if ($isBlocked) { Write-Host $line -ForegroundColor Red } else { Write-Host $line }
    }
    Write-Host ''
    Write-Host 'Номера через пробел (например: 5 12) — заблокировать/разблокировать' -ForegroundColor Cyan
    Write-Host 'P — перемерить пинг   R — снять ВСЕ блокировки   Q — выход' -ForegroundColor Cyan
    $in = (Read-Host '>').Trim()

    switch -Regex ($in) {
        '^[qQйЙ]$' { exit }
        '^[rRкК]$' {
            Remove-NetFirewallRule -Group $Group -ErrorAction SilentlyContinue
            Write-Host 'Все блокировки сняты.' -ForegroundColor Green; Start-Sleep 1; continue
        }
        '^[pPзЗ]$' { Measure-Pings $pops; continue }
        default {
            foreach ($tok in ($in -split '[\s,;]+' | Where-Object { $_ })) {
                $n = 0
                if ([int]::TryParse($tok, [ref]$n) -and $n -ge 1 -and $n -le $pops.Count) {
                    $p = $pops[$n - 1]
                    if ($blocked -contains $p.Code) {
                        Unblock-Pop $p.Code; Write-Host "Разблокирован: $($p.Name)" -ForegroundColor Green
                    } else {
                        Block-Pop $p; Write-Host "Заблокирован: $($p.Name)" -ForegroundColor Red
                    }
                } else {
                    Write-Host "Нет такого номера: $tok" -ForegroundColor Yellow
                }
            }
            Start-Sleep 1
        }
    }
}
