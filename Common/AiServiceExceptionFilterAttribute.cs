using InsoleApi.Utils;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Filters;

namespace InsoleApi.Common;

/// <summary>Keep expected AI service failures within the existing Result contract.</summary>
public sealed class AiServiceExceptionFilterAttribute : ExceptionFilterAttribute
{
    public override void OnException(ExceptionContext context)
    {
        if (context.Exception is not AiServiceException error)
            return;

        context.HttpContext.RequestServices.GetService<ILogger<AiServiceExceptionFilterAttribute>>()?
            .LogWarning("AI service request failed. Upstream status: {Status}", error.UpstreamStatusCode);
        context.Result = new JsonResult(Result.Failed(-1, error.Message));
        context.ExceptionHandled = true;
    }
}
