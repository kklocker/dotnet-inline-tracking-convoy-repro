using System.Diagnostics;
using System.Reflection;
using System.Runtime;
using System.Runtime.InteropServices;

namespace InlineTrackingConvoy;

internal static class RuntimeEnvironment
{
    public const string KnobName = "DOTNET_ProfApi_RejitOnAttach";
    private const string LegacyKnobName = "COMPlus_ProfApi_RejitOnAttach";

    private static readonly string[] s_reportedVariables =
    [
        KnobName,
        LegacyKnobName,
        "DOTNET_TieredCompilation",
        "DOTNET_TieredPGO",
        "DOTNET_ReadyToRun",
        "DOTNET_gcServer",
        "DOTNET_GCDynamicAdaptationMode",
        "CORECLR_ENABLE_PROFILING",
        "CORECLR_PROFILER",
        "DOTNET_EnableDiagnostics",
    ];

    /// <summary>
    /// The knob value as the runtime sees it (the DOTNET_ prefix wins over COMPlus_), or "unset",
    /// which means the runtime default of 1.
    /// </summary>
    public static string RejitOnAttach =>
        Environment.GetEnvironmentVariable(KnobName) ?? Environment.GetEnvironmentVariable(LegacyKnobName) ?? "unset";

    /// <summary>For example "10.0.15+a3788b71495457354b64ca8040b6ded5ff6ca4f9": the runtime version and commit.</summary>
    public static string RuntimeBuild =>
        typeof(object).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion
        ?? Environment.Version.ToString();

    public static void PrintHeader()
    {
        Console.WriteLine("InlineTrackingConvoy: JIT inline-tracking lock (JITInlineTrackingMap::s_mapCrst) convoy repro");
        Console.WriteLine($"  runtime   : {RuntimeInformation.FrameworkDescription} ({RuntimeBuild})");
        Console.WriteLine($"  os / arch : {RuntimeInformation.OSDescription} / {RuntimeInformation.ProcessArchitecture}");
        Console.WriteLine($"  cpus      : {Environment.ProcessorCount} logical");
        Console.WriteLine($"  gc        : {(GCSettings.IsServerGC ? "server" : "workstation")}, {GCSettings.LatencyMode}");
        Console.WriteLine($"  priority  : {CurrentPriority()}");
        foreach (string name in s_reportedVariables)
        {
            string? value = Environment.GetEnvironmentVariable(name);
            if (value is not null)
            {
                Console.WriteLine($"  {name}={value}");
            }
            else if (name == KnobName && Environment.GetEnvironmentVariable(LegacyKnobName) is null)
            {
                Console.WriteLine($"  {name} is unset (runtime default: 1)");
            }
        }

        if (Environment.GetEnvironmentVariable("CORECLR_ENABLE_PROFILING") == "1")
        {
            Console.WriteLine("  note: a CLR profiler is configured. The issue reproduces without one; for a clean A/B, unset CORECLR_ENABLE_PROFILING.");
        }

        Console.WriteLine();
    }

    private static string CurrentPriority()
    {
        try
        {
            using Process self = Process.GetCurrentProcess();
            return self.PriorityClass.ToString();
        }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or PlatformNotSupportedException or InvalidOperationException)
        {
            return "unknown";
        }
    }
}
