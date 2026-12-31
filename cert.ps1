
param([Parameter(Mandatory=$true)][ipaddress]$IP, [string]$Destination = "$PSScriptRoot\tls")
$ErrorActionPreference = 'Stop'
$openssl = (Get-Command openssl.exe -ErrorAction SilentlyContinue).Source
if (!$openssl) { $openssl = Join-Path (Split-Path (Split-Path (Get-Command git.exe).Source)) 'usr\bin\openssl.exe' }
if (!(Test-Path -LiteralPath $openssl)) { throw 'OpenSSL is required.' }
if (Test-Path -LiteralPath $Destination) { throw 'Please choose a new directory.' }
New-Item -ItemType Directory -Path $Destination | Out-Null
Push-Location $Destination
function Invoke-CertificateCommand {
    & $openssl @args
    if ($LASTEXITCODE) { throw 'OpenSSL failed.' }
}
try {
    @"
[req]
distinguished_name=dn
[dn]
[ca]
basicConstraints=critical,CA:TRUE,pathlen:0
keyUsage=critical,keyCertSign,cRLSign
subjectKeyIdentifier=hash
[server]
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=IP:$IP,IP:127.0.0.1,DNS:localhost
authorityKeyIdentifier=keyid
subjectKeyIdentifier=hash
"@ | Set-Content -Encoding ascii tls.cnf
    Invoke-CertificateCommand req -new -x509 -newkey rsa:3072 -nodes -config tls.cnf -extensions ca -keyout ca.key -out ca.crt -days 1825 -subj /CN=QingPan-Private-CA -quiet
    Invoke-CertificateCommand req -new -newkey rsa:2048 -nodes -keyout server.key -out server.csr -subj /CN=QingPan -config tls.cnf -quiet
    Invoke-CertificateCommand x509 -req -in server.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out server.crt -days 365 -extfile tls.cnf -extensions server
    Invoke-CertificateCommand verify -CAfile ca.crt -verify_ip $IP server.crt
    Invoke-CertificateCommand x509 -in ca.crt -outform DER -out QingPan.cer
    Get-FileHash QingPan.cer
} finally { Pop-Location }

