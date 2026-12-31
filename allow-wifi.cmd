@echo off
echo Allow TCP 8787 for Node.js on 192.168.1.6 from 192.168.1.0/24 only.
powershell.exe -NoProfile -Command "$ErrorActionPreference='Stop'; $ip=Get-NetIPAddress -IPAddress '192.168.1.6' -AddressFamily IPv4; if ($ip.PrefixLength -ne 24 -or $ip.InterfaceAlias -ne 'WLAN 2') {throw 'Check the Wi-Fi address and subnet first'}; if (-not (Get-NetFirewallRule -Name QingPanWiFi8787 -ErrorAction SilentlyContinue)) {New-NetFirewallRule -Name QingPanWiFi8787 -DisplayName 'QingPan WiFi 8787' -Direction Inbound -Action Allow -Protocol TCP -LocalPort 8787 -LocalAddress 192.168.1.6 -RemoteAddress 192.168.1.0/24 -InterfaceAlias 'WLAN 2' -Program 'C:\Program Files\nodejs\node.exe' -EdgeTraversalPolicy Block}"
pause
