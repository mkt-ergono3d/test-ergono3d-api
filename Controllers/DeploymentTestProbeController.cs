using Microsoft.AspNetCore.Mvc;

namespace InsoleApi.Controllers;

/// <summary>Read-only marker for verifying isolated test deployments.</summary>
[ApiController]
[Route("api/deployment-test/probe")]
public sealed class DeploymentTestProbeController(
    IWebHostEnvironment environment,
    IConfiguration configuration) : ControllerBase
{
    [HttpGet]
    [ResponseCache(NoStore = true, Location = ResponseCacheLocation.None)]
    public IActionResult Get()
    {
        if (!environment.IsEnvironment("Test"))
            return NotFound();

        return Ok(new
        {
            schema = 1,
            module = "api",
            probe = "codex-auto-deploy-20261123-1555",
            release = configuration["Deployment:Release"]
        });
    }
}
