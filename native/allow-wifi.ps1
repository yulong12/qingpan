#Requires -RunAsAdministrator
param([switch]$Remove)
$ErrorActionPreference='Stop'
$name='QingPanNative-WiFi-8788'
$existing=Get-NetFirewallRule -Name $name -ErrorAction SilentlyContinue
if($Remove){if($existing){Remove-NetFirewallRule -Name $name};return}
$exe=Join-Path $env:LOCALAPPDATA 'Programs\QingPanNative\QingPan.exe'
$listener=Get-NetTCPConnection -LocalPort 8788 -State Listen | Where-Object {$_.LocalAddress -ne '127.0.0.1' -and (Get-Process -Id $_.OwningProcess).Path -eq $exe}
if(@($listener).Count -ne 1){throw 'Start QingPan Native first.'}
$ip=Get-NetIPAddress -AddressFamily IPv4 -IPAddress $listener.LocalAddress
if($ip.IPAddress -ne '192.168.1.6' -or $ip.PrefixLength -ne 24 -or $ip.InterfaceAlias -ne 'WLAN 2'){throw 'The Wi-Fi network has changed. Review the address and subnet.'}
if(!$existing){
 New-NetFirewallRule -Name $name -DisplayName 'QingPan Native Wi-Fi 8788' -Program $exe -Direction Inbound -Action Allow -Protocol TCP -LocalPort 8788 -LocalAddress $ip.IPAddress -InterfaceAlias $ip.InterfaceAlias -RemoteAddress 192.168.1.0/24 -EdgeTraversalPolicy Block
}
