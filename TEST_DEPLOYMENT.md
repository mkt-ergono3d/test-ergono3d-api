# API test repository snapshot

## Email configuration and registration

Set a nonempty ZeptoMail Send Mail Token in the private runtime configuration's
`api.INSOLE_SMTP_PASSWORD` for each deployment profile that is allowed to send email.
Do not commit the token. The host supplies these settings when starting the API;
updating a user shell variable does not override an empty value supplied by the host.
Coordinate any private runtime update and API restart separately on the server.

The current transport uses `smtp.zeptomail.com:587`, mandatory STARTTLS and the
`emailapikey` SMTP username. Use the Mail Agent token, not an account login password.
The sender domain must be authorized in that Mail Agent.

Missing, empty or whitespace-only credentials are rejected before SMTP connection.
Registration, verification-email resend and password-reset email requests return a
configuration error before querying or changing database records. They retain the
existing HTTP 200 / nonzero business-code contract; HTTP 200 alone is not success.
Existing pending registrations are not deleted by this fix. After configuring email,
retry registration or resend using the normal flow.

Run `deploy/Test-MissingSmtpConfiguration.ps1` against a published Windows build to
verify the missing/whitespace guards using an intentionally unavailable database.
This test does not send email or modify a live database. A real delivery test requires
private credentials and an explicitly authorized recipient.

This is a source snapshot for isolated deployment testing. It excludes the original Git history, build artifacts, local tooling state and real credentials. Original local files were not modified.

## Required test configuration

- Replace the placeholders in appsettings.json and appsettings.Development.json, or supply ASP.NET Core environment overrides: ConnectionStrings__Primary and Jwt__Key. Configure the existing Stripe-api-key and Stripe-webhook-key configuration keys through a private deployment configuration or secret store.
- Use a separate test database and Stripe test credentials/price IDs. Do not reuse the production signing key or database.
- Set INSOLE_AI_API_KEY and INSOLE_SMTP_PASSWORD for the application if those features are required.
- The optional backup utility reads PGPASSWORD.
- The legacy SSH deployment helper reads INSOLE_DEPLOY_INT_HOST, INSOLE_DEPLOY_INT_USER, INSOLE_DEPLOY_INT_PASSWORD and the equivalent INSOLE_DEPLOY_PROD_* variables.
- deploy/int.yaml requires PRIMARY_DB. Confirm its relationship to the application's ConnectionStrings:Primary setting before using this legacy compose deployment.
- Review the existing RhinoCompute launcher path, application URLs, CORS, BAT task names and health URLs before starting this snapshot on a new instance.
- No database migration, application startup, email delivery or deployment was run as part of this upload.

Secrets must be supplied outside Git. appsettings.Local.json is ignored but is not automatically loaded by this snapshot; explicitly configure loading if you choose to use it. ASP.NET Core environment overrides or a private appsettings.Production.json are alternatives.

## Isolated Windows deployment

The Windows host tracks `main` in the three `mkt-ergono3d/test-ergono3d-*` repositories. It uses an independent Windows account, a loopback gateway at `http://127.0.0.1:18080`, and a new PostgreSQL database on loopback port `55432`. The two private repositories use individual read-only deploy keys. GitHub Actions also builds and smoke-tests the API on a GitHub-hosted runner.

- `deploy/windows-test/Initialize-TestHost.ps1` provisions a fresh test host. Run it in elevated PowerShell 7 with the approved EC2 instance ID and a verified portable .NET 8 SDK directory. The host uses the installed Node.js, Git, OpenSSH, and PostgreSQL 17 binaries.
- `Ergono3D Deployment Test - Sync` checks for updates at boot and every minute. It builds each commit in an independent directory and submits the release for activation. `Ergono3D Deployment Test - Host` starts at boot and monitors the API and Heel processes. The gateway stays on the active release until the candidate passes its own health check.
- The deployment root is `C:\ProgramData\Ergono3D\DeploymentTest`. Logs are under `logs`, release files under `releases`, and the active and previous commit IDs are recorded in `state\active.json`. Keep at least the active and previous release directories for each repository.
- API releases use the same `data\api\wwwroot\stls` directory for saved STL files and `data\stl-backup` for backup copies. Both paths are relative to the deployment root and are outside the build and release trees. Preserve both when replacing release files or rolling back. For an existing deployment, provision `data` with Modify access for the Windows test account and install the updated supervisor before the first rollout. If an old release has STL files, back up its directory and copy those files into shared storage without overwriting a different file with the same name. Verify their hashes before switching. The old `C:\backup\stls` directory is separate from the isolated store.
- During release acceptance, download the same saved STL before and after activation and rollback, and compare its bytes. For routine rollback use a previous API build with configurable STL paths so saved files and their backups both stay in the isolated store.
- API process health is `/health`. `/health/ready` also checks the isolated database and reports the active API commit. Rhino uses `RhinoCompute__ApiKey` from private runtime configuration. Keep production integrations out of `private\runtime.json`.
- Configure `rhino` in private `runtime.json` only after the instance has an authorized test license. The test launcher uses loopback port `16500` and starts Compute on the first STL request. Create a dedicated empty `Temp` directory next to the launcher. Grant the test account write access to `Temp` and `rhino-runtime.log`. Set `RhinoCompute__BaseUrl`, `RhinoCompute__LauncherPath`, `RhinoCompute__ApiKey`, `RhinoCompute__IdleSeconds` and the authorized `RHINO_TOKEN` in that section. Older releases can still run during a rollback with Compute disabled.
- The Windows test account needs read and execute access to the installed StarDesigner plugin package, including its `FootModel` and `Pads` directories. Keep that package read-only for the test account.

### Side-by-side stage profile

Run the same initializer with `-Profile Stage` to add a second deployment on the approved test instance. It tracks the same test repository branches and uses its own Windows account, scheduled tasks, release state, PostgreSQL database (`ergono_stage` on loopback port `55433`), signing key, and STL directories under `C:\ProgramData\Ergono3D\DeploymentStage`. Both builds keep Vite's `/app/` base and use the same-origin API.

The stage gateway binds to loopback port `18084`. On this test instance, Nginx exposes it over HTTP on TCP `18082`. The initializer sets the API and UI origins to the instance's current public IPv4 and that port. Update both origins in stage's private configuration if the public IP changes. Stage's Rhino and external integrations require separate configuration.
- To restore a previous release, place JSON containing its `commit` in `pending\api.json`, `pending\landing.json`, or `pending\app.json`, as appropriate. Use an atomic rename from a temporary file in the same directory. The host applies the same readiness checks to the rollback candidate and records the result in `state\active.json`.

## AI service configuration and errors

Set a valid Anthropic API key in each enabled profile's private runtime.json field
`api.INSOLE_AI_API_KEY`. The runtime file remains outside Git and release directories;
normal Git deployments preserve it. A Git push cannot supply a missing private key.
After changing runtime.json, restart the profile's Host supervisor so it reloads the
configuration; restarting only InsoleApi leaves the supervisor's cached environment.
Verify the new supervisor process and /health/ready after restarting.

AI requests use x-api-key authentication. Missing credentials, upstream authentication
failures, throttling, transport failures and timeouts return HTTP 200 with business
code -1 and a safe message, matching the frontend's existing Result contract. Raw
provider error bodies and credentials are not returned. Successful parameter generation
is unchanged. The fix does not change database schema or clear any data.

Run deploy/Test-AiServiceFailures.ps1 with a scratch directory outside the source tree.
The checks use synthetic credentials and a local HTTP handler without calling Anthropic.

## Whole-profile integration maintenance

Git deployments read credentials from each profile's private/runtime.json; they do
not obtain credentials from repository files. Normal source updates preserve this
file. The following administrative scripts are committed for review and reuse;
Sync does not execute them automatically, and pushing them does not repair a
missing server credential or install a Rhino runtime.

- Run deploy/windows-test/Test-ProfileConfiguration.ps1 to report missing core
  configuration across Test and Stage at once. Add -Probe for loopback API/database
  readiness and -RequireCore to fail on missing core settings. A configured value
  is not proof of valid provider authentication or filesystem access under the
  deployment account. Rhino can be in standby with its port closed until a job.
- Repair-TestIntegrations.ps1 accepts -ExpectedInstanceId plus a private
  -IntegrationConfigurationPath outside the repository, or a single JSON line on
  stdin. Its required fields are aiKey, smtpPassword, stripeKey (sk_test_ only),
  googleClientId and prices (download, lite, pro). Supply the existing approved
  credentials privately. Never commit the input file or runtime backups.
- The repair validates the EC2 instance, existing database markers, Rhino binaries,
  registered StarDesigner model package, and Stripe test prices before mutation.
  It backs up runtime.json, fills the two profiles, copies a dedicated Stage Rhino
  runtime to port 16502 and grants the Stage account access. It preserves existing distinct
  Stage Rhino credentials, databases, saved STLs and other runtime fields. Test's
  Rhino installation and license must already be configured and authorized.
- Use -WhatIf to preview the repair after its read-only validation. Public origins
  default to an existing usable origin or the instance IP on 18081/18082; pass
  -TestOrigin and -StageOrigin for approved HTTPS test domains.
- Run Restart-TestHost.ps1 -DeploymentProfile Test and then the same command for
  Stage to reload private configuration. It restarts only that profile's gateway
  process tree and waits for the same API release to be ready. This briefly stops
  that profile's API, PostgreSQL and on-demand Rhino processes. Do not run during
  API activation. Existing database and schema markers are required before restart.

Google allowed origins and Stripe webhook delivery need separate provider-side
registration for the final HTTPS addresses. The repair does not reuse an unrelated
webhook signing secret or redirect the existing Stripe endpoint. These registrations
and an actual parameter-to-STL generation test remain separate acceptance checks;
/health/ready alone verifies only API/database readiness.

STL failure alert emails are disabled by default in the isolated Test environment,
including both deployment profiles. Set StlGenerationAlerts__Enabled=true privately
only when alert delivery is intended. Normal environments keep alerts enabled.
Registration and password-reset email behavior is unchanged.
