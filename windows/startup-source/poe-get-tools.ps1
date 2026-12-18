param(
  [Parameter(Mandatory = $true, Position = 0)]
  [ValidateSet("poe1", "poe2")]
  [string]$target,
  [string]$StatusDir
)

function Invoke-PoeTools {
  param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("poe1", "poe2")]
    [string]$Target,
    [string]$StatusDir
  )

  $jobs = @(
    Start-ToolJob -FunctionName "Get-PoeFilters" -Target $Target -StatusDir $StatusDir
    Start-ToolJob -FunctionName "Get-TradeOverlay" -Target $Target -StatusDir $StatusDir
  )

  Wait-Job -Job $jobs | Out-Null

  $failed = $false
  foreach ($job in $jobs) {
    $output = Receive-Job -Job $job

    if ($job.State -ne "Completed") {
      Write-Error "Job failed: $($job.Name)"
      $failed = $true
      continue
    }

    $exitCode = 1
    if ($output -is [System.Array] -and $output.Count -gt 0 -and $output[-1] -is [int]) {
      $exitCode = [int]$output[-1]
    }
    elseif ($output -is [int]) {
      $exitCode = [int]$output
    }

    if ($exitCode -ne 0) {
      Write-Error "Function failed in job $($job.Name) with code $exitCode"
      $failed = $true
    }
  }

  Remove-Job -Job $jobs -Force

  if ($failed) {
    return 1
  }

  return 0
}

function New-TempDir {
  $path = Join-Path ([System.IO.Path]::GetTempPath()) "poe-tools-$([guid]::NewGuid())"
  return (New-Item -ItemType Directory -Path $path).FullName
}

# Each tool writes its latest step to its own file in -StatusDir, which poe.ahk2 polls to show progress.
function Set-ToolStatus {
  param(
    [string]$Path,
    [Parameter(Mandatory = $true)]
    [string]$Label,
    [Parameter(Mandatory = $true)]
    [string]$Text,
    [switch]$Failed
  )

  $line = "${Label}: $Text"
  if ($Failed) {
    Write-Error $line
  }
  else {
    Write-Host $line -ForegroundColor Cyan
  }

  if (-not $Path) {
    return
  }
  # Progress is cosmetic: a write that races the reader must not fail the download.
  Set-Content -Path $Path -Value $line -Encoding utf8 -ErrorAction SilentlyContinue
}

# Jobs run in a fresh session, so the functions they call are re-declared there from their source.
function Start-ToolJob {
  param(
    [Parameter(Mandatory = $true)]
    [string]$FunctionName,
    [Parameter(Mandatory = $true)]
    [string]$Target,
    [string]$StatusDir
  )

  $statusFile = if ($StatusDir) { Join-Path $StatusDir "$FunctionName.txt" }
  $definitions = @{}
  foreach ($name in "Set-ToolStatus", "New-TempDir", $FunctionName) {
    $definitions[$name] = (Get-Item "Function:\$name").ScriptBlock.ToString()
  }

  Start-Job -Name $FunctionName -ScriptBlock {
    param($Definitions, $FunctionName, $Target, $StatusFile)
    foreach ($entry in $Definitions.GetEnumerator()) {
      Set-Item -Path "Function:\$($entry.Key)" -Value $entry.Value
    }
    & $FunctionName -Target $Target -StatusFile $StatusFile
  } -ArgumentList $definitions, $FunctionName, $Target, $statusFile
}

function Get-PoeFilters {
  param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("poe1", "poe2")]
    [string]$Target,
    [string]$StatusFile
  )

  $status = @{ Path = $StatusFile; Label = "Filter" }
  $targetDir = switch ($Target) {
    "poe1" { Join-Path $env:USERPROFILE "Documents\My Games\Path of Exile" }
    "poe2" { Join-Path $env:USERPROFILE "Documents\My Games\Path of Exile 2" }
  }

  # PoE1 and PoE2 filters live in separate NeverSink repos
  $repo = switch ($Target) {
    "poe1" { "NeverSinkDev/NeverSink-Filter" }
    "poe2" { "NeverSinkDev/NeverSink-Filter-for-PoE2" }
  }
  $repoName = $repo.Split('/')[-1]

  if (-not (Test-Path -Path $targetDir)) {
    Set-ToolStatus @status -Failed -Text "Target directory does not exist: $targetDir"
    return 1
  }

  Set-ToolStatus @status -Text "Fetching releases from $repo..."
  $releases = gh release list --repo $repo --json "tagName,name" --limit 10 | ConvertFrom-Json

  # Alpha versions have an 'a' in the tag name
  $latestNonAlpha = $releases | Where-Object { $_.tagName -notmatch '[aA]' } | Select-Object -First 1

  if ($null -eq $latestNonAlpha) {
    Set-ToolStatus @status -Failed -Text "No non-alpha releases found"
    return 1
  }

  $version = $latestNonAlpha.tagName

  $workDir = New-TempDir
  try {
    $zipFile = Join-Path $workDir "filters.zip"
    $extractDir = Join-Path $workDir "filters"

    Set-ToolStatus @status -Text "Downloading $version..."
    gh release download $version --repo $repo --archive=zip -O $zipFile
    if ($LASTEXITCODE -ne 0) {
      Set-ToolStatus @status -Failed -Text "Download failed for $repo $version"
      return 1
    }

    Set-ToolStatus @status -Text "Extracting $version..."
    Expand-Archive -Path $zipFile -DestinationPath $extractDir -Force

    # The source archive wraps everything in a <repoName>-<version> folder
    $releaseFolder = Get-ChildItem -Path $extractDir -Directory |
    Where-Object { $_.Name -like "$repoName-*" } |
    Select-Object -First 1

    if ($null -eq $releaseFolder) {
      Set-ToolStatus @status -Failed -Text "No extracted $repoName-* folder found under $extractDir"
      return 1
    }

    # Only top-level .filter files; subfolders hold style variants
    $filterFiles = Get-ChildItem -Path $releaseFolder.FullName -File -Filter "*.filter"

    if ($filterFiles.Count -eq 0) {
      Set-ToolStatus @status -Failed -Text "No .filter files found directly under $($releaseFolder.FullName)"
      return 1
    }

    Copy-Item -Path $filterFiles.FullName -Destination $targetDir -Force
  }
  finally {
    Remove-Item -Path $workDir -Recurse -Force -ErrorAction SilentlyContinue
  }

  Set-ToolStatus @status -Text "Updated to $version ($($filterFiles.Count) files)"
  return 0
}

function Get-TradeOverlay {
  param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("poe1", "poe2")]
    [string]$Target,
    [string]$StatusFile
  )

  # Exiled Exchange 2 is the PoE2 fork of Awakened PoE Trade; both publish a portable <Prefix>-<version>.exe
  $overlay = switch ($Target) {
    "poe1" { @{ Title = "Awakened PoE Trade"; Repo = "SnosMe/awakened-poe-trade"; AssetPrefix = "Awakened-PoE-Trade"; Name = "awakened-poe-trade" } }
    "poe2" { @{ Title = "Exiled Exchange 2"; Repo = "Kvan7/Exiled-Exchange-2"; AssetPrefix = "Exiled-Exchange-2"; Name = "exiled-exchange-2" } }
  }
  $destinationDir = "C:\BrunoLM\Games\PoE"
  $status = @{ Path = $StatusFile; Label = $overlay.Title }

  Set-ToolStatus @status -Text "Fetching latest release from $($overlay.Repo)..."
  $tagName = gh release view --repo $overlay.Repo --json tagName --jq ".tagName"

  if ([string]::IsNullOrWhiteSpace($tagName)) {
    Set-ToolStatus @status -Failed -Text "Could not determine latest release of $($overlay.Repo)"
    return 1
  }

  $version = $tagName.TrimStart('v', 'V')
  $assetName = "$($overlay.AssetPrefix)-$version.exe"

  $workDir = New-TempDir
  try {
    Set-ToolStatus @status -Text "Downloading $assetName..."
    gh release download $tagName --repo $overlay.Repo --pattern $assetName --dir $workDir
    $assetFile = Join-Path $workDir $assetName
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -Path $assetFile)) {
      Set-ToolStatus @status -Failed -Text "Expected asset not found after download: $assetName"
      return 1
    }

    New-Item -ItemType Directory -Path $destinationDir -Force | Out-Null
    $destinationFile = Join-Path $destinationDir "$($overlay.Name).exe"
    Copy-Item -Path $assetFile -Destination $destinationFile -Force
  }
  finally {
    Remove-Item -Path $workDir -Recurse -Force -ErrorAction SilentlyContinue
  }

  # The version lives in the marker's file name so it shows at a glance in Explorer
  Remove-Item -Path (Join-Path $destinationDir "$($overlay.Name)-*.txt") -ErrorAction SilentlyContinue
  $versionFile = Join-Path $destinationDir "$($overlay.Name)-$version.txt"
  Set-Content -Path $versionFile -Value $version -Encoding ascii

  Set-ToolStatus @status -Text "Updated to $version"
  return 0
}

exit (Invoke-PoeTools -Target $target -StatusDir $StatusDir)
