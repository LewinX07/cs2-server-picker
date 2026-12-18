# CS2 Server Picker - blocks selected CS2 datacenters via Windows Firewall
# Usage: double-click Start.bat (it will ask for administrator rights itself)

$Group  = 'CS2ServerPicker'
$Prefix = 'CS2Picker_'
$Url    = 'https://api.steampowered.com/ISteamApps/GetSDRConfig/v1/?appid=730'

# --- administrator rights ---
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit
}

try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$Host.UI.RawUI.WindowTitle = 'CS2 Server Picker'

function Get-Pops {
    Write-Host 'Loading Valve server list...' -ForegroundColor Cyan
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
    Write-Host 'Measuring ping...' -ForegroundColor Cyan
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

# --- firewall check ---
$fwOff = Get-NetFirewallProfile | Where-Object { -not $_.Enabled }
if ($fwOff) {
    Write-Host "WARNING: the firewall is disabled for these profiles: $($fwOff.Name -join ', '). Blocking does not work without it." -ForegroundColor Yellow
    Read-Host 'Press Enter to continue'
}

try { $pops = Get-Pops } catch {
    Write-Host "Failed to download the server list: $($_.Exception.Message)" -ForegroundColor Red
    Read-Host 'Press Enter to exit'; exit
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
        if ($isBlocked) { $ping = 'BLOCKED' } elseif ($p.Ping -ne $null) { $ping = "$($p.Ping) ms" } else { $ping = '-' }
        $line = '{0,3}. {1,-6} {2,-38} {3,8}' -f ($i + 1), $p.Code, $p.Name, $ping
        if ($isBlocked) { Write-Host $line -ForegroundColor Red } else { Write-Host $line }
    }
    Write-Host ''
    Write-Host 'Numbers separated by spaces (e.g. 5 12) - block/unblock' -ForegroundColor Cyan
    Write-Host 'P - re-measure ping   R - remove ALL blocks   Q - quit' -ForegroundColor Cyan
    $in = (Read-Host '>').Trim()

    switch -Regex ($in) {
        '^[qQ\u0439\u0419]$' { exit }
        '^[rR\u043A\u041A]$' {
            Remove-NetFirewallRule -Group $Group -ErrorAction SilentlyContinue
            Write-Host 'All blocks removed.' -ForegroundColor Green; Start-Sleep 1; continue
        }
        '^[pP\u0437\u0417]$' { Measure-Pings $pops; continue }
        default {
            foreach ($tok in ($in -split '[\s,;]+' | Where-Object { $_ })) {
                $n = 0
                if ([int]::TryParse($tok, [ref]$n) -and $n -ge 1 -and $n -le $pops.Count) {
                    $p = $pops[$n - 1]
                    if ($blocked -contains $p.Code) {
                        Unblock-Pop $p.Code; Write-Host "Unblocked: $($p.Name)" -ForegroundColor Green
                    } else {
                        Block-Pop $p; Write-Host "Blocked: $($p.Name)" -ForegroundColor Red
                    }
                } else {
                    Write-Host "No such number: $tok" -ForegroundColor Yellow
                }
            }
            Start-Sleep 1
        }
    }
}
