[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][ValidateSet('Test','Stage')][string]$DeploymentProfile)


$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Net.Http
$handler=New-Object Net.Http.HttpClientHandler
$handler.UseProxy=$false
$http=New-Object Net.Http.HttpClient($handler)
$http.Timeout=[TimeSpan]::FromSeconds(5)
$reports=@()
try {
 foreach($profile in $DeploymentProfile){
  $root="C:\ProgramData\Ergono3D\Deployment$profile"
  $cfg=Get-Content -Raw -LiteralPath (Join-Path $root 'private\runtime.json')|ConvertFrom-Json
  $state=Get-Content -Raw -LiteralPath (Join-Path $root 'state\active.json')|ConvertFrom-Json
  $expected=$state.api.current
  $databaseMarker=Join-Path $root 'database\PG_VERSION'
  if(-not (Test-Path -LiteralPath $databaseMarker)){throw 'Existing test database marker is absent; restart aborted.'}
  if(-not (Test-Path -LiteralPath (Join-Path $root 'database\schema-initialized'))){throw 'Existing schema marker is absent; restart aborted.'}
  $databaseMarkerHash=(Get-FileHash -LiteralPath $databaseMarker -Algorithm SHA256).Hash
  $task="Ergono3D Deployment $profile - Host"
  $oldNodes=@(Get-NetTCPConnection -State Listen -LocalPort $cfg.webPort -ErrorAction SilentlyContinue|ForEach-Object {$_.OwningProcess}|Sort-Object -Unique)
  $stopped=$false
  try {
   if(-not $PSCmdlet.ShouldProcess($task,'Restart the isolated host process tree to reload private configuration')){continue}
   Stop-ScheduledTask -TaskName $task
   $stopped=$true
   $deadline=(Get-Date).AddSeconds(15)
   while((Get-ScheduledTask -TaskName $task).State -eq 'Running' -and (Get-Date) -lt $deadline){Start-Sleep -Milliseconds 250}
   foreach($gatewayId in $oldNodes){
    $gateway=Get-CimInstance Win32_Process -Filter "ProcessId=$gatewayId"
    if($gateway){
     $command=$gateway.CommandLine.Replace('/','\')
     if($gateway.Name -ne 'node.exe' -or $command -notlike "*$root*" -or $command -notlike '*site.mjs*'){throw 'The remaining listener is not the expected isolated gateway.'}
     $null=& taskkill.exe /PID $gatewayId /T /F 2>&1
     if($LASTEXITCODE -ne 0 -and (Get-Process -Id $gatewayId -ErrorAction SilentlyContinue)){throw 'The isolated gateway process tree did not stop.'}
    }
   }
   Start-ScheduledTask -TaskName $task
   $stopped=$false
   $deadline=(Get-Date).AddSeconds(60)
   $healthy=$false
   while((Get-Date) -lt $deadline){
    try {
     $ready=$http.GetStringAsync("http://127.0.0.1:$($cfg.webPort)/health/ready").GetAwaiter().GetResult()|ConvertFrom-Json
     $newNodes=@(Get-NetTCPConnection -State Listen -LocalPort $cfg.webPort -ErrorAction SilentlyContinue|ForEach-Object {$_.OwningProcess}|Sort-Object -Unique)
     if($ready.release -ceq $expected -and $newNodes.Count -gt 0 -and -not @($newNodes|Where-Object {$_ -in $oldNodes}).Count){$healthy=$true;break}
    } catch {}
    Start-Sleep -Seconds 1
   }
   if(-not $healthy){throw "The $profile host did not reload successfully."}
   if((Get-FileHash -LiteralPath $databaseMarker -Algorithm SHA256).Hash -cne $databaseMarkerHash){throw 'The database marker changed unexpectedly.'}
   $reports+=@{profile=$profile;hostReloaded=$true;release=$ready.release;databaseMarkerPreserved=$true;gatewayPids=$newNodes}
  } finally {if($stopped){Start-ScheduledTask -TaskName $task}}
 }
 $reports|ConvertTo-Json -Depth 5 -Compress
} finally {$http.Dispose()}
