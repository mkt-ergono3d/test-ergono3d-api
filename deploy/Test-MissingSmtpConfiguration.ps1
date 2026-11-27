[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PublishDirectory,
    [Parameter(Mandatory)][string]$ScratchDirectory
)

$ErrorActionPreference = 'Stop'
$publish = (Resolve-Path -LiteralPath $PublishDirectory).Path
$scratch = [IO.Path]::GetFullPath($ScratchDirectory)
[void][IO.Directory]::CreateDirectory($scratch)
$variables = @('ASPNETCORE_ENVIRONMENT', 'DOTNET_ENVIRONMENT', 'ASPNETCORE_URLS',
    'Deployment__LogDirectory', 'ConnectionStrings__Primary', 'Jwt__Key', 'INSOLE_SMTP_PASSWORD')
$previous = @{}
foreach ($name in $variables) { $previous[$name] = [Environment]::GetEnvironmentVariable($name) }

try {
    foreach ($scenario in 'missing', 'whitespace') {
        $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
        try { $listener.Start(); $port = $listener.LocalEndpoint.Port } finally { $listener.Stop() }
        $env:ASPNETCORE_ENVIRONMENT = 'Test'
        $env:DOTNET_ENVIRONMENT = 'Test'
        $env:ASPNETCORE_URLS = "http://127.0.0.1:$port"
        $env:Deployment__LogDirectory = Join-Path $scratch "$scenario-logs"
        $env:ConnectionStrings__Primary = 'Host=127.0.0.1;Port=1;Database=smoke;Username=smoke;Timeout=1'
        $env:Jwt__Key = [Guid]::NewGuid().ToString('N') + [Guid]::NewGuid().ToString('N')
        [Environment]::SetEnvironmentVariable('INSOLE_SMTP_PASSWORD', $(if ($scenario -eq 'whitespace') { '   ' } else { $null }))
        $process = Start-Process -FilePath (Join-Path $publish 'InsoleApi.exe') -WorkingDirectory $publish `
            -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $scratch "$scenario.stdout.log") `
            -RedirectStandardError (Join-Path $scratch "$scenario.stderr.log")
        try {
            $origin = "http://127.0.0.1:$port"
            $healthy = $false
            $deadline = [DateTime]::UtcNow.AddSeconds(40)
            while (-not $process.HasExited -and [DateTime]::UtcNow -lt $deadline) {
                try { $healthy = (Invoke-RestMethod "$origin/health" -NoProxy -TimeoutSec 2) -ceq 'OK' } catch { }
                if ($healthy) { break }
                Start-Sleep -Milliseconds 250
            }
            if (-not $healthy) { throw 'The isolated API did not start.' }
            $ready = Invoke-WebRequest "$origin/health/ready" -NoProxy -SkipHttpErrorCheck -TimeoutSec 5
            if ([int]$ready.StatusCode -ne 503) { throw 'The regression test requires an unreachable database.' }
            $body = @{ email = 'smtp-configuration-probe@example.invalid'; password = 'local-smoke-test-only'; language = 'en' } | ConvertTo-Json
            foreach ($route in 'register', 'register-resend', 'reset-password-email') {
                $response = Invoke-WebRequest "$origin/api/v1/user/$route" -Method Post -Body $body `
                    -ContentType 'application/json' -NoProxy -SkipHttpErrorCheck -TimeoutSec 5
                $result = $response.Content | ConvertFrom-Json
                if ([int]$response.StatusCode -ne 200 -or $result.code -ne -1 -or
                    $result.message -cne 'Email service is not configured. Please contact support.') {
                    throw "Missing SMTP guard failed for $scenario/$route."
                }
                Write-Output "Passed $scenario/${route}: configuration failure returned before accessing the unavailable database."
            }
        } finally {
            if (-not $process.HasExited) { Stop-Process -InputObject $process; $null = $process.WaitForExit(10000) }
            $process.Dispose()
        }
    }
} finally {
    foreach ($name in $variables) { [Environment]::SetEnvironmentVariable($name, $previous[$name]) }
}
