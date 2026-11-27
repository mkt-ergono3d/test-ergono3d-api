[CmdletBinding()]
param([Parameter(Mandatory)][string]$ScratchDirectory)

$ErrorActionPreference = 'Stop'
$scratch = [IO.Path]::GetFullPath($ScratchDirectory)
$source = (Resolve-Path (Join-Path $PSScriptRoot '../InsoleApi.csproj')).Path
if ($scratch.StartsWith((Split-Path $source), [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Use a scratch directory outside the API source tree.'
}
[void][IO.Directory]::CreateDirectory($scratch)
$escapedSource = [Security.SecurityElement]::Escape($source)
@"
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><OutputType>Exe</OutputType><TargetFramework>net8.0</TargetFramework><ImplicitUsings>enable</ImplicitUsings><Nullable>enable</Nullable></PropertyGroup>
  <ItemGroup><FrameworkReference Include="Microsoft.AspNetCore.App" /><ProjectReference Include="$escapedSource" /></ItemGroup>
</Project>
"@ | Set-Content (Join-Path $scratch 'AiFailureChecks.csproj') -Encoding utf8
@'
using System.Net;
using System.Reflection;
using InsoleApi.Common;
using InsoleApi.Utils;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Abstractions;
using Microsoft.AspNetCore.Mvc.Filters;
using Microsoft.AspNetCore.Routing;
using Microsoft.Extensions.DependencyInjection;

var ai = typeof(AiServiceException).Assembly.GetType("InsoleApi.Utils.AI")!;
var create = ai.GetMethod("CreateClient", BindingFlags.NonPublic | BindingFlags.Static)!;
var send = ai.GetMethod("SendRequestAsync", BindingFlags.NonPublic | BindingFlags.Static)!;
var original = Environment.GetEnvironmentVariable("INSOLE_AI_API_KEY");
void Check(bool condition, string name) { if (!condition) throw new Exception(name); Console.WriteLine("Passed: " + name); }
try {
    foreach (var key in new string?[] { null, "", "   " }) {
        Environment.SetEnvironmentVariable("INSOLE_AI_API_KEY", key);
        try { create.Invoke(null, null); throw new Exception("Missing credential was accepted."); }
        catch (TargetInvocationException error) {
            Check(error.InnerException is AiServiceException { UpstreamStatusCode: null } failure &&
                failure.Message == "AI service is not configured. Please contact support.", "empty credential rejected before network access");
        }
    }
    Environment.SetEnvironmentVariable("INSOLE_AI_API_KEY", "test-key-not-a-real-credential");
    using (var configured = (HttpClient)create.Invoke(null, null)!) {
        Check(configured.DefaultRequestHeaders.GetValues("x-api-key").Single() == "test-key-not-a-real-credential" &&
            configured.DefaultRequestHeaders.Authorization is null, "exactly one authentication method");
    }
    foreach (var code in new[] { 401, 403, 429, 500, 529 }) {
        using var client = new HttpClient(new FakeHandler(_ => Task.FromResult(new HttpResponseMessage((HttpStatusCode)code) {
            Content = new StringContent("private-upstream-body-must-not-leak")
        })));
        using var content = new StringContent("{}");
        try { await (Task<string>)send.Invoke(null, new object[] { client, content })!; throw new Exception("Upstream failure was accepted."); }
        catch (AiServiceException error) {
            var expected = code is 401 or 403 ? "AI service authentication failed. Please contact support." :
                code == 429 ? "AI service is busy. Please try again later." : "AI service is temporarily unavailable. Please try again later.";
            Check(error.UpstreamStatusCode == code && error.Message == expected, "safe upstream error " + code);
        }
    }
    foreach (var error in new Exception[] { new HttpRequestException("private transport detail"), new TaskCanceledException("private timeout detail") }) {
        using var client = new HttpClient(new FakeHandler(_ => Task.FromException<HttpResponseMessage>(error)));
        using var content = new StringContent("{}");
        try { await (Task<string>)send.Invoke(null, new object[] { client, content })!; throw new Exception("Transport failure was accepted."); }
        catch (AiServiceException failure) {
            Check(failure.Message == (error is TaskCanceledException ? "AI service request timed out. Please try again later." :
                "AI service is temporarily unavailable. Please try again later."), "safe " + error.GetType().Name);
        }
    }
    using (var client = new HttpClient(new FakeHandler(_ => Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent("unchanged-success-body") })))) {
        using var content = new StringContent("{}");
        Check(await (Task<string>)send.Invoke(null, new object[] { client, content })! == "unchanged-success-body", "success body preserved");
    }
    using var services = new ServiceCollection().AddLogging().BuildServiceProvider();
    var action = new ActionContext(new DefaultHttpContext { RequestServices = services }, new RouteData(), new ActionDescriptor());
    var filter = new AiServiceExceptionFilterAttribute();
    var context = new ExceptionContext(action, new List<IFilterMetadata>()) { Exception = new AiServiceException("safe message", 401) };
    filter.OnException(context);
    Check(context.ExceptionHandled && context.Result is JsonResult { Value: Result { Code: -1, Message: "safe message" } }, "existing business error contract preserved");
    var unexpected = new ExceptionContext(action, new List<IFilterMetadata>()) { Exception = new InvalidOperationException("unrelated bug") };
    filter.OnException(unexpected);
    Check(!unexpected.ExceptionHandled && unexpected.Result is null, "unrelated errors remain visible");
} finally { Environment.SetEnvironmentVariable("INSOLE_AI_API_KEY", original); }

sealed class FakeHandler(Func<HttpRequestMessage, Task<HttpResponseMessage>> respond) : HttpMessageHandler {
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) => respond(request);
}
'@ | Set-Content (Join-Path $scratch 'Program.cs') -Encoding utf8
dotnet run --project (Join-Path $scratch 'AiFailureChecks.csproj') --configuration Release --verbosity quiet
if ($LASTEXITCODE -ne 0) { throw 'AI service regression checks failed.' }
