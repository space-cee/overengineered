#Underengineered
# -LocalOnly prepares this checkout for Studio. -Publish is a separate, explicit live config operation.
[CmdletBinding(DefaultParameterSetName = "Local")]
param(
    [Parameter(ParameterSetName = "Local")][switch]$LocalOnly,
    [Parameter(ParameterSetName = "Live", Mandatory = $true)][switch]$Publish
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$marker = Join-Path $root ".studio-save-export"
$directory = Join-Path $env:LOCALAPPDATA "OverEngineered"
$keyPath = Join-Path $directory "no2-noe-v1.dpapi"

function Get-PublicKey([string]$Seed) {
    if ($Seed -cnotmatch '^[0-9a-fA-F]{64}$') { throw "Invalid Ed25519 seed." }
    # Keep the seed off command lines and out of the node process environment.
    $derive = @'
let s='';
process.stdin.on('data',d=>s+=d).on('end',()=>{
    const c=require('node:crypto');
    const key=c.createPrivateKey({key:Buffer.concat([Buffer.from('302e020100300506032b657004220420','hex'),Buffer.from(s.trim(),'hex')]),format:'der',type:'pkcs8'});
    const pub=c.createPublicKey(key);
    const msg=Buffer.from('no2/noe save signing test');
    if(!c.verify(null,msg,pub,c.sign(null,msg,key))) process.exit(1);
    console.log(pub.export({format:'der',type:'spki'}).subarray(-32).toString('hex'));
});
'@
    $result = $Seed | node -e ($derive)
    if ($LASTEXITCODE -ne 0 -or $result -cnotmatch '^[0-9a-f]{64}$') { throw "Public key derivation failed." }
    return $result
}

if (-not (Test-Path -LiteralPath $keyPath)) {
    if ($Publish -or (Test-Path -LiteralPath $marker)) {
        throw "Missing local signing key. Restore the original protected file before proceeding."
    }
    $null = [IO.Directory]::CreateDirectory($directory)
    $bytes = New-Object byte[] 32
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    $hex = [BitConverter]::ToString($bytes).Replace("-", "").ToLowerInvariant()
    $protected = ConvertFrom-SecureString (ConvertTo-SecureString $hex -AsPlainText -Force)
    $stream = [IO.File]::Open($keyPath, "CreateNew", "Write", "None")
    try {
        $ciphertext = [Text.Encoding]::ASCII.GetBytes($protected)
        $stream.Write($ciphertext, 0, $ciphertext.Length)
    } finally { $stream.Dispose() }
}

$secret = ConvertTo-SecureString ([IO.File]::ReadAllText($keyPath))
$seed = [Net.NetworkCredential]::new("", $secret).Password
$publicKey = Get-PublicKey $seed
if ((Test-Path -LiteralPath $marker) -and [IO.File]::ReadAllText($marker).Trim() -cne $publicKey) {
    throw "This checkout expects another signing key. No key was replaced."
}
Write-Host "no2/noe Ed25519 public key: $publicKey"
if (-not $Publish) {
    [IO.File]::WriteAllText($marker, $publicKey)
    Write-Host "Local signing enabled. Keep place.rbxl private. No Roblox config was changed."
    return
}

$universeId = Read-Host "Universe ID for no2/noe"
if ($universeId -notmatch '^[1-9][0-9]*$') { throw "Invalid universe ID." }
$secureKey = Read-Host "Open Cloud API key" -AsSecureString
$headers = @{ "x-api-key" = [Net.NetworkCredential]::new("", $secureKey).Password }
$base = "https://apis.roblox.com/creator-configs-public-api/v1/configs/universes/$universeId/repositories/InExperienceConfig"

function Get-PublishedKey {
    $config = Invoke-RestMethod -Method Get -Uri $base -Headers $headers
    return [string]$config.entries.PRIVATESAVETOKEN
}

$existing = Get-PublishedKey
if ($existing) {
    if ($existing -ne $seed) { throw "Different live signing key found. Refusing to rotate it." }
    Write-Host "The live key already matches."
    return
}
Write-Warning "Publishing config also deploys other unpublished config changes in this experience."
if ((Read-Host "Publish PRIVATESAVETOKEN to universe $universeId now? (y/n)") -ne "y") { return }
$draft = Invoke-RestMethod -Method Patch -Uri "$base/draft" -Headers $headers -ContentType "application/json" -Body (@{ entries = @{ PRIVATESAVETOKEN = $seed } } | ConvertTo-Json -Compress)
$deployment = @{ draftHash = $draft.draftHash; message = "Save export signing key"; deploymentStrategy = "Immediate" }
Invoke-RestMethod -Method Post -Uri "$base/publish" -Headers $headers -ContentType "application/json" -Body ($deployment | ConvertTo-Json -Compress) | Out-Null
if ((Get-PublishedKey) -ne $seed) { throw "Could not confirm the live signing key." }
Write-Host "Confirmed live key matches the local public key."
