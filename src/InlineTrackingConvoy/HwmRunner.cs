using System.Diagnostics;
using System.Runtime;

namespace InlineTrackingConvoy;

/// <summary>
/// Single-threaded, so no contention: measures how the cost of one call grows with the number of
/// dynamic methods that are alive at the same time.
/// <para>
/// Why it grows: JITInlineTrackingMap keeps, per inlinee, a list of the methods it was inlined into
/// (the inliner is the root method being compiled, here a DynamicMethodDesc). Before each insert it
/// scans that list linearly for a duplicate, while holding s_mapCrst, and entries are never removed.
/// A freed DynamicMethodDesc is recycled, and its old entries match the recycled pointer. So the list
/// length tracks the high-water mark of concurrently live dynamic methods, not the number of compiles.
/// Hence: retain delegates and the cost per call rises; drop them (--drop) and it stays flat; release
/// them after growth and most of the extra cost remains, because the lists do not shrink.
/// </para>
/// </summary>
internal static class HwmRunner
{
    public static int Run(Options options)
    {
        Workload workload = Workload.Create(options.Workload, options.Inlinees);
        workload.Validate();

        int bucket = options.Bucket;
        int buckets = Math.Max(1, options.Live / bucket);
        Console.WriteLine(
            $"mode=hwm workload={workload.Name} live={(long)buckets * bucket} bucket={bucket} " +
            $"retain={(options.Drop ? "no (--drop: full GC between buckets)" : "yes")} post={options.PostBuckets}");
        Console.WriteLine(
            $"One thread. 'live' counts calls whose delegates are still reachable; each holds about " +
            $"{workload.RetainedDynamicMethodsPerCall} dynamic methods.");

        // Warm-up: JIT and tier up the harness, the expression compiler and LINQ. Not retained.
        _ = Measure(workload, bucket, retain: null);
        FullCollect();

        var retained = options.Drop ? null : new List<object>(buckets * bucket);
        var rows = new List<Row>(buckets);
        long calls = 0;

        Console.WriteLine();
        Console.WriteLine("          live      calls    ms/call  JIT ms/call  methods/call");
        for (int i = 0; i < buckets; i++)
        {
            Row row = Measure(workload, bucket, retained);
            calls += bucket;
            row = row with { Index = i, Calls = calls, Live = retained?.Count ?? 0 };
            rows.Add(row);
            Print("BUCKET", row);
            if (options.Drop)
            {
                FullCollect();
            }
        }

        double first = rows[0].MsPerCall;
        double last = rows[^1].MsPerCall;
        Console.WriteLine(
            $"growth: {first:0.000} -> {last:0.000} ms per call ({last / first:0.00}x) " +
            $"from {rows[0].Live:N0} to {rows[^1].Live:N0} live calls");

        var post = new List<Row>(options.PostBuckets);
        if (options.PostBuckets > 0)
        {
            int released = retained?.Count ?? 0;
            retained = null;
            FullCollect();
            Console.WriteLine($"post: released {released:N0} retained calls, ran a full GC; the inline-tracking lists do not shrink");
            for (int i = 0; i < options.PostBuckets; i++)
            {
                calls += bucket;
                Row row = Measure(workload, bucket, retain: null) with { Index = i, Calls = calls, Live = 0 };
                post.Add(row);
                Print("POST", row);
                FullCollect();
            }
        }

        GC.KeepAlive(retained);

        double postMs = post.Count > 0 ? post.Average(r => r.MsPerCall) : double.NaN;
        Console.WriteLine(new ResultLine("RESULT")
            .Add("mode", "hwm")
            .Add("workload", workload.Name)
            .Add("inlinees", options.Inlinees)
            .Add("rejit_on_attach", RuntimeEnvironment.RejitOnAttach)
            .Add("drop", options.Drop ? "true" : "false")
            .Add("live", rows[^1].Live)
            .Add("bucket", bucket)
            .Add("first_ms", first, "0.0000")
            .Add("last_ms", last, "0.0000")
            .Add("growth", last / first, "0.00")
            .Add("first_jit_ms", rows[0].JitMsPerCall, "0.0000")
            .Add("last_jit_ms", rows[^1].JitMsPerCall, "0.0000")
            .Add("slope_us_per_1k_calls", Slope(rows) * 1000 * 1000, "0.00")
            .Add("post_ms", postMs, "0.0000")
            .Add("post_vs_first", postMs / first, "0.00"));
        return 0;
    }

    private static Row Measure(Workload workload, int count, List<object>? retain)
    {
        TimeSpan jit0 = JitInfo.GetCompilationTime(currentThread: true);
        long methods0 = JitInfo.GetCompiledMethodCount(currentThread: true);
        long t0 = Stopwatch.GetTimestamp();
        for (int i = 0; i < count; i++)
        {
            object handle = workload.Execute();
            retain?.Add(handle);
        }

        double ms = Stopwatch.GetElapsedTime(t0).TotalMilliseconds;
        double jitMs = (JitInfo.GetCompilationTime(currentThread: true) - jit0).TotalMilliseconds;
        long methods = JitInfo.GetCompiledMethodCount(currentThread: true) - methods0;
        return new Row(0, 0, 0, ms / count, jitMs / count, (double)methods / count);
    }

    private static void Print(string tag, Row row)
    {
        Console.WriteLine(
            $"  {tag,-6} {row.Live,9:N0} {row.Calls,10:N0} {row.MsPerCall,10:0.000} {row.JitMsPerCall,12:0.000} {row.MethodsPerCall,13:0.00}");
        Console.WriteLine(new ResultLine(tag)
            .Add("index", row.Index)
            .Add("live", row.Live)
            .Add("calls", row.Calls)
            .Add("ms_per_call", row.MsPerCall, "0.0000")
            .Add("jit_ms_per_call", row.JitMsPerCall, "0.0000")
            .Add("methods_per_call", row.MethodsPerCall, "0.00"));
    }

    // Least-squares slope of ms/call against cumulative calls (equal to live calls when retaining).
    private static double Slope(List<Row> rows)
    {
        if (rows.Count < 2)
        {
            return double.NaN;
        }

        double meanX = rows.Average(r => (double)r.Calls);
        double meanY = rows.Average(r => r.MsPerCall);
        double sxy = rows.Sum(r => (r.Calls - meanX) * (r.MsPerCall - meanY));
        double sxx = rows.Sum(r => (r.Calls - meanX) * (r.Calls - meanX));
        return sxy / sxx;
    }

    // A dynamic method is freed, and its MethodDesc recycled, by its resolver's finalizer, which
    // needs more than one GC cycle. Collect until that has happened.
    private static void FullCollect()
    {
        for (int i = 0; i < 3; i++)
        {
            GC.Collect(GC.MaxGeneration, GCCollectionMode.Forced, blocking: true, compacting: true);
            GC.WaitForPendingFinalizers();
        }
    }

    private readonly record struct Row(int Index, long Calls, long Live, double MsPerCall, double JitMsPerCall, double MethodsPerCall);
}
