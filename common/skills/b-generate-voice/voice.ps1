#requires -Version 7
<#
.SYNOPSIS
  Generate an MP3 with edge-tts through a local wireproxy tunnel, or list the available voices.

.DESCRIPTION
  Writes the MP3 to the system temp folder and prints its full path as the last line of output.
  Requests only ever go through the proxy: if the tunnel cannot be brought up, the script throws.
  A tunnel that is already listening is reused and left running; one started here is stopped on exit.
#>
[CmdletBinding(DefaultParameterSetName = 'Text')]
param(
  [Parameter(Mandatory, ParameterSetName = 'Text', Position = 0)][string]$Text,
  [Parameter(Mandatory, ParameterSetName = 'File')][string]$TextFile,
  [Parameter(Mandatory, ParameterSetName = 'List')][switch]$ListVoices,
  [Parameter(ParameterSetName = 'List')][string]$Filter = '',
  [string]$Voice = 'en-US-AriaNeural',
  [ValidatePattern('^[+-]\d+%$')][string]$Rate = '+0%',
  [ValidatePattern('^[+-]\d+%$')][string]$Volume = '+0%',
  [ValidatePattern('^[+-]\d+Hz$')][string]$Pitch = '+0Hz',
  [string]$ProxyConfig = (Join-Path $HOME '.config\wireproxy\claws-us-ca-la.conf'),
  [int]$ProxyPort = 18081
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$proxyLog = Join-Path ([IO.Path]::GetTempPath()) "wireproxy-http-$ProxyPort.log"

function Invoke-Main {
  if ($PSCmdlet.ParameterSetName -eq 'File' -and -not (Test-Path -LiteralPath $TextFile -PathType Leaf)) {
    throw "Text file not found: $TextFile"
  }
  $content = if ($TextFile) { Get-Content -LiteralPath $TextFile -Raw } else { $Text }
  if (-not $ListVoices -and [string]::IsNullOrWhiteSpace($content)) { throw 'There is no text to speak.' }

  $env:PYTHONUTF8 = '1'
  $tunnel = Start-Tunnel
  try {
    if ($ListVoices) { return Get-Voices }
    New-VoiceFile $content
  }
  finally {
    if ($tunnel) { Stop-Tunnel $tunnel }
  }
}

# Returns the wireproxy process when this run started it, or nothing when one was already listening.
function Start-Tunnel {
  $owner = Get-PortOwner $ProxyPort
  if ($owner -eq 'wireproxy') { return }
  if ($owner) { throw "Port $ProxyPort is in use by '$owner', not wireproxy." }
  if (-not (Test-Path -LiteralPath $ProxyConfig)) { throw "wireproxy config not found: $ProxyConfig" }

  $lines = Get-Content -LiteralPath $ProxyConfig
  $wgConfig = $lines | Where-Object { $_ -match '^\s*WGConfig\s*=' } | Select-Object -First 1
  if (-not $wgConfig) { throw "No WGConfig line in $ProxyConfig" }

  # Two tunnels sharing one WireGuard key keep taking the session from each other.
  foreach ($line in $lines) {
    if ($line -notmatch '^\s*BindAddress\s*=.*:(\d+)\s*$') { continue }
    $port = [int]$Matches[1]
    if (Get-PortOwner $port) {
      throw "The tunnel in $ProxyConfig is already running on port $port without an HTTP proxy on $ProxyPort. Stop it first, or pass -ProxyConfig with a different profile."
    }
  }

  # edge-tts only accepts an HTTP proxy, and the profile only exposes SOCKS5.
  $httpConfig = Join-Path ([IO.Path]::GetTempPath()) "wireproxy-http-$ProxyPort.conf"
  Set-Content -LiteralPath $httpConfig -Value $wgConfig, '[http]', "BindAddress = 127.0.0.1:$ProxyPort"
  try {
    $process = Start-Process wireproxy -ArgumentList '-s', '-c', "`"$httpConfig`"" -WindowStyle Hidden -PassThru -RedirectStandardError $proxyLog
    $deadline = (Get-Date).AddSeconds(15)
    while (-not (Get-PortOwner $ProxyPort)) {
      if ($process.HasExited) { throw "wireproxy exited: $(Get-Content -LiteralPath $proxyLog -Raw)" }
      if ((Get-Date) -gt $deadline) {
        Stop-Tunnel $process
        throw "wireproxy did not open port $ProxyPort within 15 seconds."
      }
      Start-Sleep -Milliseconds 200
    }
    return $process
  }
  finally {
    Remove-Item -LiteralPath $httpConfig -Force -ErrorAction SilentlyContinue
  }
}

# wireproxy holds its log open, so the log can only be deleted once the process is gone.
function Stop-Tunnel($process) {
  Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
  $process.WaitForExit()
  Remove-Item -LiteralPath $proxyLog -Force -ErrorAction SilentlyContinue
}

function Get-PortOwner([int]$port) {
  $listener = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $listener) { return }
  (Get-Process -Id $listener.OwningProcess).ProcessName
}

function Get-Voices {
  $voices = Invoke-EdgeTts @('--list-voices')
  $voices | Select-Object -First 2
  $voices | Select-Object -Skip 2 | Where-Object { $_ -match [regex]::Escape($Filter) }
}

function New-VoiceFile([string]$content) {
  $temp = [IO.Path]::GetTempPath()
  $name = 'voice-{0:yyyyMMdd-HHmmss-fff}-{1}' -f (Get-Date), $Voice
  $mp3 = Join-Path $temp "$name.mp3"
  $source = Join-Path $temp "$name.txt"
  Set-Content -LiteralPath $source -Value $content -Encoding utf8NoBOM
  try {
    Invoke-EdgeTts @('--voice', $Voice, "--rate=$Rate", "--volume=$Volume", "--pitch=$Pitch", '--file', $source, '--write-media', $mp3, '--write-subtitles', 'NUL', '--no-progress') | Out-Null
    if (-not (Test-Path -LiteralPath $mp3) -or -not (Get-Item -LiteralPath $mp3).Length) { throw 'edge-tts returned no audio.' }
    $mp3
  }
  catch {
    Remove-Item -LiteralPath $mp3 -Force -ErrorAction SilentlyContinue
    throw
  }
  finally {
    Remove-Item -LiteralPath $source -Force -ErrorAction SilentlyContinue
  }
}

function Invoke-EdgeTts([string[]]$arguments) {
  $output = & python -m edge_tts --proxy "http://127.0.0.1:$ProxyPort" @arguments 2>&1 | ForEach-Object { "$_" }
  if ($LASTEXITCODE) { throw "edge-tts failed ($LASTEXITCODE): $($output | Select-Object -Last 1)" }
  $output
}

Invoke-Main
