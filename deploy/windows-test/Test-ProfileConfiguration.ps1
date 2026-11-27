[CmdletBinding()]
param(
    [ValidateSet('Test','Stage')][string[]]$DeploymentProfile = @('Test','Stage'),
    [string]$DeploymentBase = 'C:\ProgramData\Ergono3D',
    [switch]$Probe,
    [switch]$RequireCore
)

$ErrorActionPreference = 'Stop'
function Test-Configured($Value) {
    return -not [string]::IsNullOrWhiteSpace([string]$Value) -and
        [string]$Value -notmatch '^(?:REPLACE_|YOUR_|TEST_ONLY_)'
}
$reports = @()
foreach ($profile in $DeploymentProfile) {
    $root = Join-Path $DeploymentBase "Deployment$profile"
    $runtimePath = Join-Path $root 'private\runtime.json'
    $cfg = Get-Content -Raw -LiteralPath $runtimePath | ConvertFrom-Json
    $effective = @{}
    foreach ($section in @($cfg.api, $cfg.rhino)) {
        if ($section) { foreach ($field in $section.PSObject.Properties) { $effective[$field.Name] = $field.Value } }
    }
    $core = @{}
    foreach ($name in 'ConnectionStrings__Primary','Jwt__Key','Jwt__Issuer','Jwt__Audience',
        'INSOLE_AI_API_KEY','INSOLE_SMTP_PASSWORD','RhinoCompute__ApiKey','RHINO_TOKEN') {
        $core[$name] = Test-Configured $effective[$name]
    }
    $cs = New-Object System.Data.Common.DbConnectionStringBuilder
    try {
        $cs.set_ConnectionString([string]$effective.ConnectionStrings__Primary)
        $server = if ($cs.ContainsKey('Host')) { $cs.get_Item('Host') } elseif ($cs.ContainsKey('Server')) { $cs.get_Item('Server') } else { '' }
        $expectedPort = if ($profile -eq 'Stage') { '55433' } else { '55432' }
        $core.DatabaseIsolated = $server -in @('127.0.0.1','localhost') -and $cs.ContainsKey('Port') -and
            [string]$cs.get_Item('Port') -eq $expectedPort
    } catch { $core.DatabaseIsolated = $false }
    $endpoint = $null
    $expectedRhinoPort = if ($profile -eq 'Stage') { 16502 } else { 16500 }
    $core.RhinoEndpointIsolated = [Uri]::TryCreate([string]$effective.RhinoCompute__BaseUrl, [UriKind]::Absolute, [ref]$endpoint) -and
        $endpoint.IsLoopback -and $endpoint.Scheme -eq 'http' -and $endpoint.Port -eq $expectedRhinoPort -and
        $endpoint.AbsolutePath -eq '/' -and [string]::IsNullOrEmpty($endpoint.UserInfo + $endpoint.Query + $endpoint.Fragment)
    $launcher = [string]$effective.RhinoCompute__LauncherPath
    $core.RhinoLauncherExists = (Test-Configured $launcher) -and (Test-Path -LiteralPath $launcher -PathType Leaf)
    if ($core.RhinoLauncherExists) {
        $rhinoRoot = Split-Path -Parent $launcher
        foreach ($name in 'rhino.compute','compute.geometry') {
            $core["$name executable"] = Test-Path -LiteralPath (Join-Path $rhinoRoot "$name\$name.exe") -PathType Leaf
        }
        $core.RhinoTempExists = Test-Path -LiteralPath (Join-Path $rhinoRoot 'Temp') -PathType Container
    }
    foreach ($name in 'database\PG_VERSION','database\schema-initialized','data\api\wwwroot\stls','data\stl-backup') {
        $core[$name] = Test-Path -LiteralPath (Join-Path $root $name)
    }
    foreach ($name in 'ApplicationUrl','Web-UI Application URL','PublicWebsite') {
        $origin = $null
        $core[$name] = [Uri]::TryCreate([string]$effective[$name], [UriKind]::Absolute, [ref]$origin) -and
            $origin.Scheme -in @('http','https') -and -not $origin.IsLoopback -and $origin.AbsolutePath -eq '/'
    }
    $external = @{
        StripeTestKeyConfigured = ([string]$effective['Stripe-api-key'] -like 'sk_test_*')
        StripeWebhookSecretConfigured = (Test-Configured $effective['Stripe-webhook-key'])
        GoogleClientConfigured = (Test-Configured $effective['GoogleLogin-ClientId'])
        ProviderRegistrations = 'Verify Google allowed origins and the Stripe webhook destination separately.'
    }
    foreach ($name in 'download','lite','pro') { $external["StripePrice_$name"] = Test-Configured $effective["Price__$name"] }
    $publicUri = $null; $ip = $null
    $external.GoogleHttpsDomainConfigured = [Uri]::TryCreate([string]$effective.ApplicationUrl, [UriKind]::Absolute, [ref]$publicUri) -and
        $publicUri.Scheme -eq 'https' -and -not [Net.IPAddress]::TryParse($publicUri.Host, [ref]$ip)
    $probeResult = $null
    if ($Probe) {
        Add-Type -AssemblyName System.Net.Http
        $handler = New-Object Net.Http.HttpClientHandler
        $handler.UseProxy = $false
        $http = New-Object Net.Http.HttpClient($handler)
        $http.Timeout = [TimeSpan]::FromSeconds(5)
        try {
            $response = $http.GetAsync("http://127.0.0.1:$($cfg.webPort)/health/ready").GetAwaiter().GetResult()
            $probeResult = @{ status = [int]$response.StatusCode; ready = $response.IsSuccessStatusCode }
        } catch { $probeResult = @{ ready = $false; error = $_.Exception.GetType().Name } }
        finally { $http.Dispose() }
    }
    $missing = @($core.Keys | Where-Object { -not $core[$_] } | Sort-Object)
    $reports += @{ profile = $profile; coreConfigured = ($missing.Count -eq 0); missingCore = $missing;
        coreChecks = $core; externalChecks = $external; readiness = $probeResult }
}
$reports | ConvertTo-Json -Depth 8
if ($RequireCore -and @($reports | Where-Object { -not $_.coreConfigured }).Count) {
    throw 'One or more deployment profiles have incomplete core configuration; see the full report above.'
}
