using System.Diagnostics;
using System.Globalization;
using System.Runtime;

namespace InlineTrackingConvoy;

/// <summary>Process-wide counters, sampled at the edges of a measurement window.</summary>
internal readonly record struct Snapshot(
    long Timestamp,
    TimeSpan JitTime,
    long JitMethods,
    TimeSpan CpuTime,
    long MonitorContentions,
    int Gen0,
    int Gen1,
    int Gen2)
{
    public static Snapshot Take() => new(
        Stopwatch.GetTimestamp(),
        JitInfo.GetCompilationTime(currentThread: false),
        JitInfo.GetCompiledMethodCount(currentThread: false),
        Environment.CpuUsage.TotalTime,
        Monitor.LockContentionCount,
        GC.CollectionCount(0),
        GC.CollectionCount(1),
        GC.CollectionCount(2));

    public double SecondsUntil(in Snapshot later) => Stopwatch.GetElapsedTime(Timestamp, later.Timestamp).TotalSeconds;
}

/// <summary>
/// A machine-readable summary line, "RESULT key=value ...", which the A/B scripts parse.
/// Values never contain spaces, and numbers use the invariant culture.
/// </summary>
internal sealed class ResultLine(string tag)
{
    private readonly List<string> _fields = [];

    public ResultLine Add(string key, string value)
    {
        _fields.Add($"{key}={value}");
        return this;
    }

    public ResultLine Add(string key, long value) => Add(key, value.ToString(CultureInfo.InvariantCulture));

    public ResultLine Add(string key, double value, string format = "0.###") =>
        Add(key, double.IsFinite(value) ? value.ToString(format, CultureInfo.InvariantCulture) : "nan");

    public override string ToString() => $"{tag} {string.Join(' ', _fields)}";
}
