using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;

namespace InlineTrackingConvoy;

internal enum RunMode
{
    Throughput,
    Hwm,
}

internal sealed class OptionsException(string message) : Exception(message);

internal sealed record Options
{
    public const string Usage = """
        Usage: InlineTrackingConvoy [options]

        Modes:
          --mode throughput               N threads, each compiling per call (default). Reports calls/s, latency,
                                          JIT time per method, threads inside the JIT and cores busy.
          --mode hwm                      One thread. Retains every compiled delegate and reports cost per call
                                          as the number of live dynamic methods grows.

        Options:
          --workload compile|queryable    compile:   Expression<Func<Order,OrderDto>>.Compile() + one invoke per call (default)
                                          queryable: list.AsQueryable().Where(..).Select(projection).ToList() per call
                                          inlinees:  compile a tree calling --inlinees distinct tiny static methods (all inlined)
                                          build:     build (do not compile) the same tree: allocation-only control
                                          compute:   pure integer arithmetic: hardware-scaling control
                                          dynmethod: the inlinees method emitted directly with Reflection.Emit (no expression library)
                                          asmbuilder: the same method as a static method on a type in a new AssemblyBuilder (not a dynamic method)
          --inlinees <k>                  inlinees workload: distinct inlined methods per compiled tree, 0..64 (default 16)
          --concurrency <n>               worker threads (throughput; default 4 x logical CPUs)
          --warmup <seconds>              warm-up before the measured window (throughput; default 10)
          --duration <seconds>            measured window (throughput; default 30)
          --preload <n>                   first compile and retain n calls' delegates on all cores, so the inline
                                          tracking lists start long, as in a long-running app (throughput; default 0)
          --live <n>                      calls to retain (hwm; default 50000)
          --bucket <n>                    calls per measured bucket (hwm; default 1000)
          --drop                          hwm: do not retain. Force a GC between buckets so dynamic methods are recycled
          --post <n>                      hwm: after --live, release everything, run a full GC, measure n more buckets (default 2)
          --priority <class>              this process's priority class: Normal, BelowNormal, Idle, ...
          -h, --help

        The runtime reads the knob under test from the environment, once, at startup:
          DOTNET_ProfApi_RejitOnAttach=1   (runtime default) inline tracking on
          DOTNET_ProfApi_RejitOnAttach=0   inline tracking off: no JITInlineTrackingMap, no s_mapCrst
        """;

    public RunMode Mode { get; init; } = RunMode.Throughput;

    public WorkloadKind Workload { get; init; } = WorkloadKind.Compile;

    public int Inlinees { get; init; } = 16;

    public int Concurrency { get; init; } = Environment.ProcessorCount * 4;

    public double WarmupSeconds { get; init; } = 10;

    public double DurationSeconds { get; init; } = 30;

    public int Preload { get; init; }

    public int Live { get; init; } = 50_000;

    public int Bucket { get; init; } = 1_000;

    public bool Drop { get; init; }

    public int PostBuckets { get; init; } = 2;

    public ProcessPriorityClass? Priority { get; init; }

    public bool ShowHelp { get; init; }

    public static Options Parse(IReadOnlyList<string> args)
    {
        var options = new Options();
        for (int i = 0; i < args.Count; i++)
        {
            string arg = args[i];
            if (arg is "-h" or "-?" or "/?" or "--help")
            {
                options = options with { ShowHelp = true };
                continue;
            }

            if (!arg.StartsWith("--", StringComparison.Ordinal) || arg.Length == 2)
            {
                throw new OptionsException($"unexpected argument '{arg}'");
            }

            string name = arg[2..];
            string? inlineValue = null;
            int equals = name.IndexOf('=', StringComparison.Ordinal);
            if (equals >= 0)
            {
                inlineValue = name[(equals + 1)..];
                name = name[..equals];
            }

            string Value()
            {
                if (inlineValue is not null)
                {
                    return inlineValue;
                }

                if (i + 1 >= args.Count)
                {
                    throw new OptionsException($"--{name} requires a value");
                }

                return args[++i];
            }

            options = name.ToLowerInvariant() switch
            {
                "mode" => options with { Mode = ParseEnum<RunMode>(name, Value()) },
                "workload" => options with { Workload = ParseEnum<WorkloadKind>(name, Value()) },
                "inlinees" => options with { Inlinees = ParseInt(name, Value(), min: 0) },
                "concurrency" or "threads" => options with { Concurrency = ParseInt(name, Value(), min: 1) },
                "warmup" => options with { WarmupSeconds = ParseSeconds(name, Value(), min: 0) },
                "duration" => options with { DurationSeconds = ParseSeconds(name, Value(), min: 0.1) },
                "preload" => options with { Preload = ParseInt(name, Value(), min: 0) },
                "live" => options with { Live = ParseInt(name, Value(), min: 1) },
                "bucket" => options with { Bucket = ParseInt(name, Value(), min: 1) },
                "drop" => options with { Drop = inlineValue is null || ParseBool(name, inlineValue) },
                "post" => options with { PostBuckets = ParseInt(name, Value(), min: 0) },
                "priority" => options with { Priority = ParseEnum<ProcessPriorityClass>(name, Value()) },
                _ => throw new OptionsException($"unknown option '--{name}'"),
            };
        }

        return options;
    }

    public void ApplyPriority()
    {
        if (Priority is not { } priority)
        {
            return;
        }

        try
        {
            using Process self = Process.GetCurrentProcess();
            self.PriorityClass = priority;
        }
        catch (Exception ex) when (ex is Win32Exception or PlatformNotSupportedException or InvalidOperationException)
        {
            Console.Error.WriteLine($"warning: could not set priority class {priority}: {ex.Message}");
        }
    }

    private static T ParseEnum<T>(string name, string value)
        where T : struct, Enum
    {
        if (!int.TryParse(value, out _) && Enum.TryParse(value, ignoreCase: true, out T result) && Enum.IsDefined(result))
        {
            return result;
        }

        throw new OptionsException($"invalid value '{value}' for --{name}; expected one of: {string.Join(", ", Enum.GetNames<T>())}");
    }

    private static int ParseInt(string name, string value, int min)
    {
        if (int.TryParse(value.Replace("_", "", StringComparison.Ordinal), NumberStyles.Integer, CultureInfo.InvariantCulture, out int result) && result >= min)
        {
            return result;
        }

        throw new OptionsException($"invalid value '{value}' for --{name}; expected an integer >= {min}");
    }

    private static double ParseSeconds(string name, string value, double min)
    {
        string number = value.EndsWith('s') ? value[..^1] : value;
        if (double.TryParse(number, NumberStyles.Float, CultureInfo.InvariantCulture, out double result) && result >= min && double.IsFinite(result))
        {
            return result;
        }

        throw new OptionsException($"invalid value '{value}' for --{name}; expected seconds >= {min.ToString(CultureInfo.InvariantCulture)}");
    }

    private static bool ParseBool(string name, string value) => value.ToLowerInvariant() switch
    {
        "true" or "1" or "yes" => true,
        "false" or "0" or "no" => false,
        _ => throw new OptionsException($"invalid value '{value}' for --{name}; expected true or false"),
    };
}
