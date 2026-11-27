[CmdletBinding(SupportsShouldProcess)]
param(
 [Parameter(Mandatory)][string]$ExpectedInstanceId,
 [string]$IntegrationConfigurationPath,
 [string]$TestOrigin,
 [string]$StageOrigin
)

$ErrorActionPreference='Stop'
# Supply credentials through a private file outside the repository, or one JSON line on stdin.
if($IntegrationConfigurationPath){
 $inputPath=(Resolve-Path -LiteralPath $IntegrationConfigurationPath).Path
 $repository=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
 if($inputPath.StartsWith($repository+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)){throw 'Store integration credentials outside the repository.'}
 $payload=Get-Content -Raw -LiteralPath $inputPath|ConvertFrom-Json
}else{
 $inputLine=[Console]::In.ReadLine()
 if([string]::IsNullOrWhiteSpace($inputLine)){throw 'Supply private integration configuration before running this script.'}
 $payload=$inputLine|ConvertFrom-Json
}
$base='C:\ProgramData\Ergono3D'
$testRoot=Join-Path $base 'DeploymentTest'
$stageRoot=Join-Path $base 'DeploymentStage'
$test=Get-Content -Raw -LiteralPath (Join-Path $testRoot 'private\runtime.json')|ConvertFrom-Json
if(-not $test.rhino.RHINO_TOKEN -or -not $test.rhino.RhinoCompute__ApiKey){throw 'The existing Rhino configuration is incomplete.'}
if([string]::IsNullOrWhiteSpace([string]$payload.aiKey) -or [string]::IsNullOrWhiteSpace([string]$payload.smtpPassword)){throw 'Existing AI or SMTP configuration is absent.'}
foreach($product in 'download','lite','pro'){
 if(-not $payload.prices -or [string]::IsNullOrWhiteSpace([string]$payload.prices.$product)){throw 'All three Stripe test prices are required.'}
}
if([string]$payload.googleClientId -notmatch '\.apps\.googleusercontent\.com$'){throw 'Supply the existing Google OAuth client ID.'}
function Resolve-Origin([string]$requested,[string]$existing,[string]$fallback){
 foreach($value in @($requested,$existing,$fallback)){
  if([string]::IsNullOrWhiteSpace($value)){continue}
  $uri=$null
  if([Uri]::TryCreate($value,[UriKind]::Absolute,[ref]$uri) -and $uri.Scheme -in 'http','https' -and -not $uri.IsLoopback -and $uri.AbsolutePath -eq '/' -and -not $uri.UserInfo -and -not $uri.Query -and -not $uri.Fragment){return $uri.GetLeftPart([UriPartial]::Authority)}
  if($value -ceq $requested){throw 'Specify a public HTTP or HTTPS origin without a path, credentials, query or fragment.'}
 }
 throw 'No valid public origin is available.'
}
$wc=New-Object Net.WebClient;$wc.Proxy=$null
$wc.Headers.Add('X-aws-ec2-metadata-token-ttl-seconds','60')
$token=$wc.UploadString('http://169.254.169.254/latest/api/token','PUT','')
$wc.Headers.Clear();$wc.Headers.Add('X-aws-ec2-metadata-token',$token)
if($wc.DownloadString('http://169.254.169.254/latest/meta-data/instance-id') -cne $ExpectedInstanceId){throw 'Unexpected server identity.'}
$publicIp=$wc.DownloadString('http://169.254.169.254/latest/meta-data/public-ipv4')
$wc.Dispose()
function Set-Field($object,[string]$name,$value){$object|Add-Member -NotePropertyName $name -NotePropertyValue $value -Force}
function Checked-Acl([string[]]$arguments){$null=& icacls.exe @arguments;if($LASTEXITCODE -ne 0){throw 'Unable to grant isolated runtime access.'}}
Add-Type -AssemblyName System.Net.Http
$http=New-Object Net.Http.HttpClient
$http.Timeout=[TimeSpan]::FromSeconds(20)
$stripe=@{keyValid=$false;pricesValid=$false;requiresHttpsWebhook=$true}
if($payload.stripeKey -like 'sk_test_*'){
 $http.DefaultRequestHeaders.Authorization=New-Object Net.Http.Headers.AuthenticationHeaderValue('Bearer',[string]$payload.stripeKey)
 $reply=$http.GetAsync('https://api.stripe.com/v1/account').GetAwaiter().GetResult()
 $stripe.keyStatus=[int]$reply.StatusCode
 if($reply.IsSuccessStatusCode){
  $stripe.keyValid=$true;$priceChecks=@()
  foreach($entry in @($payload.prices.PSObject.Properties|Where-Object {$_.Name -in 'download','lite','pro'})){
   $reply=$http.GetAsync('https://api.stripe.com/v1/prices/'+[Uri]::EscapeDataString([string]$entry.Value)).GetAwaiter().GetResult()
   $price=$null;if($reply.IsSuccessStatusCode){$price=$reply.Content.ReadAsStringAsync().GetAwaiter().GetResult()|ConvertFrom-Json}
   $priceChecks+=@{product=$entry.Name;httpStatus=[int]$reply.StatusCode;valid=($price -and -not $price.livemode -and $price.active)}
  }
  $stripe.priceChecks=$priceChecks
  $stripe.pricesValid=($priceChecks.Count -eq 3 -and @($priceChecks|Where-Object {-not $_.valid}).Count -eq 0)
 }
}else{$stripe.keyStatus='no-test-key'}
$http.Dispose()
$rhinoSource=Split-Path -Parent $test.rhino.RhinoCompute__LauncherPath
$rhinoDestination=Join-Path $stageRoot 'rhino'
$pluginRegistry='Registry::HKEY_LOCAL_MACHINE\SOFTWARE\McNeel\Rhinoceros\8.0\Plug-ins\7355edc2-05bb-4430-9d56-d36e91a8fffa\PlugIn'
$pluginPath=[string](Get-ItemProperty -LiteralPath $pluginRegistry).FileName
$pluginDirectory=[IO.Path]::GetFullPath((Split-Path -Parent $pluginPath))
if(-not (Test-Path -LiteralPath $pluginPath) -or -not (Test-Path -LiteralPath (Join-Path $pluginDirectory 'FootModel')) -or -not (Test-Path -LiteralPath (Join-Path $pluginDirectory 'Pads'))){throw 'The registered plugin package or model directories are missing.'}
foreach($directory in 'rhino.compute','compute.geometry'){
 if(-not (Test-Path -LiteralPath (Join-Path $rhinoSource ($directory+'\'+$directory+'.exe')))){throw 'An existing Rhino runtime executable is missing.'}
}
if(-not ($stripe.keyValid -and $stripe.pricesValid)){throw 'Validate a working Stripe test key and three active test prices before repairing integrations.'}
foreach($profile in 'Test','Stage'){
 $root=Join-Path $base "Deployment$profile"
 foreach($marker in 'database\PG_VERSION','database\schema-initialized'){
  if(-not (Test-Path -LiteralPath (Join-Path $root $marker))){throw 'An existing isolated database marker is missing.'}
 }
}
$origins=@{}
foreach($profile in 'Test','Stage'){
 $root=Join-Path $base "Deployment$profile"
 $cfg=Get-Content -Raw -LiteralPath (Join-Path $root 'private\runtime.json')|ConvertFrom-Json
 $requested=if($profile -eq 'Test'){$TestOrigin}else{$StageOrigin}
 $port=if($profile -eq 'Test'){18081}else{18082}
 $origins[$profile]=Resolve-Origin $requested ([string]$cfg.api.ApplicationUrl) "http://${publicIp}:$port"
}
if(-not $PSCmdlet.ShouldProcess('DeploymentTest and DeploymentStage','Back up and repair private integration configuration, install the isolated Stage Rhino runtime, and grant runtime permissions')){return}
if(Test-Path -LiteralPath $rhinoDestination){
 foreach($directory in 'rhino.compute','compute.geometry'){if(-not (Test-Path -LiteralPath (Join-Path $rhinoDestination ($directory+'\'+$directory+'.exe')))){throw 'The Stage Rhino runtime directory is incomplete; inspect it before continuing.'}}
 if(-not (Test-Path -LiteralPath (Join-Path $rhinoDestination 'Launch-TestRhino.cmd'))){throw 'The Stage Rhino launcher is missing.'}
}else{
 [void][IO.Directory]::CreateDirectory($rhinoDestination)
 foreach($directory in 'rhino.compute','compute.geometry'){
  Copy-Item -LiteralPath (Join-Path $rhinoSource $directory) -Destination (Join-Path $rhinoDestination $directory) -Recurse
 }
 [void][IO.Directory]::CreateDirectory((Join-Path $rhinoDestination 'Temp'))
 $launcher=[IO.File]::ReadAllText($test.rhino.RhinoCompute__LauncherPath).Replace('16500','16502')
 [IO.File]::WriteAllText((Join-Path $rhinoDestination 'Launch-TestRhino.cmd'),$launcher,(New-Object Text.UTF8Encoding($false)))
 [IO.File]::WriteAllText((Join-Path $rhinoDestination 'rhino-runtime.log'),'')
}
$stageUser=(Get-LocalUser -Name 'ergono3d-stage').SID.Value
Checked-Acl @($rhinoDestination,'/grant:r',"*${stageUser}:(OI)(CI)(RX)")
Checked-Acl @((Join-Path $rhinoDestination 'Temp'),'/grant:r',"*${stageUser}:(OI)(CI)(M)")
Checked-Acl @((Join-Path $rhinoDestination 'rhino-runtime.log'),'/grant:r',"*${stageUser}:(M)")
Checked-Acl @($pluginDirectory,'/grant:r',"*${stageUser}:(OI)(CI)(RX)")
$reports=@()
foreach($profile in 'Test','Stage'){
 $root=Join-Path $base "Deployment$profile"
 $p=Join-Path $root 'private\runtime.json'
 $cfg=Get-Content -Raw -LiteralPath $p|ConvertFrom-Json
 $port=if($profile -eq 'Test'){18081}else{18082}
 $origin=$origins[$profile]
 Set-Field $cfg.api 'INSOLE_AI_API_KEY' ([string]$payload.aiKey)
 Set-Field $cfg.api 'INSOLE_SMTP_PASSWORD' ([string]$payload.smtpPassword)
 Set-Field $cfg.api 'GoogleLogin-ClientId' ([string]$payload.googleClientId)
 foreach($name in 'ApplicationUrl','Web-UI Application URL','PublicWebsite'){Set-Field $cfg.api $name $origin}
 if($stripe.keyValid -and $stripe.pricesValid){
  Set-Field $cfg.api 'Stripe-api-key' ([string]$payload.stripeKey)
  foreach($entry in @($payload.prices.PSObject.Properties|Where-Object {$_.Name -in 'download','lite','pro'})){Set-Field $cfg.api ('Price__'+$entry.Name) ([string]$entry.Value)}
 }
 if($profile -eq 'Stage'){
  if(-not $cfg.rhino){Set-Field $cfg 'rhino' ([pscustomobject]@{})}
  if([string]::IsNullOrWhiteSpace($cfg.rhino.RhinoCompute__ApiKey) -or $cfg.rhino.RhinoCompute__ApiKey -ceq $test.rhino.RhinoCompute__ApiKey){
   $random=New-Object byte[] 32;$rng=[Security.Cryptography.RandomNumberGenerator]::Create();$rng.GetBytes($random);$rng.Dispose()
   Set-Field $cfg.rhino 'RhinoCompute__ApiKey' ([Convert]::ToBase64String($random))
  }
  if([string]::IsNullOrWhiteSpace($cfg.rhino.RHINO_TOKEN)){Set-Field $cfg.rhino 'RHINO_TOKEN' $test.rhino.RHINO_TOKEN}
  Set-Field $cfg.rhino 'RhinoCompute__BaseUrl' 'http://127.0.0.1:16502'
  Set-Field $cfg.rhino 'RhinoCompute__LauncherPath' (Join-Path $rhinoDestination 'Launch-TestRhino.cmd')
  if(-not $cfg.rhino.RhinoCompute__IdleSeconds){Set-Field $cfg.rhino 'RhinoCompute__IdleSeconds' '90'}
 }
 $expected=$cfg|ConvertTo-Json -Depth 30 -Compress
 $temporary=Join-Path $root ('private\runtime.full-'+[Guid]::NewGuid().ToString('N')+'.tmp')
 $backup=Join-Path $root ('private\runtime.before-full-'+(Get-Date -Format 'yyyyMMdd-HHmmss-fff')+'.json')
 [IO.File]::WriteAllText($temporary,$expected,(New-Object Text.UTF8Encoding($false)))
 [IO.File]::Replace($temporary,$p,$backup)
 if(((Get-Content -Raw -LiteralPath $p|ConvertFrom-Json)|ConvertTo-Json -Depth 30 -Compress) -cne $expected){throw 'Runtime verification failed.'}
 $reports+=@{profile=$profile;origin=$origin;aiConfigured=$true;smtpConfigured=$true;googleClientConfigured=$true;stripeConfigured=($stripe.keyValid -and $stripe.pricesValid);rhinoConfigured=$true;backup=$backup}
}
@{profiles=$reports;stripe=$stripe;googleOriginPendingHttps=$true;webhookPendingHttps=$true;stageRuntimeFiles=@(Get-ChildItem $rhinoDestination -Recurse -File).Count}|ConvertTo-Json -Depth 8 -Compress
