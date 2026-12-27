using System.ComponentModel.DataAnnotations;
using System.Reflection;

namespace NovApp.Infrastructure;

/// <summary>
/// Validates a positional record against the DataAnnotations on its primary constructor parameters: where
/// <c>record R([Required] string X)</c> puts the attribute, and what AddValidation() checks for HTTP requests.
/// <see cref="Validator.ValidateObject(object, ValidationContext, bool)"/> reads property attributes only, so it would
/// accept anything. Use it wherever input skips the HTTP pipeline: AI tool arguments, MCP calls, imports.
/// </summary>
public static class RecordValidation
{
    /// <exception cref="ValidationException">The first rule the value breaks.</exception>
    public static void Validate<T>(T value) where T : notnull
    {
        var constructor = typeof(T).GetConstructors().MaxBy(c => c.GetParameters().Length)
            ?? throw new InvalidOperationException($"{typeof(T).Name} has no public constructor.");
        foreach (var parameter in constructor.GetParameters())
        {
            var property = typeof(T).GetProperty(parameter.Name!) ?? throw new InvalidOperationException($"{typeof(T).Name}.{parameter.Name} has no property.");
            var context = new ValidationContext(value) { MemberName = property.Name, DisplayName = property.Name };
            Validator.ValidateValue(property.GetValue(value), context, parameter.GetCustomAttributes<ValidationAttribute>(inherit: true));
        }
    }
}
