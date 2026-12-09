using System.Diagnostics;

namespace InlineTrackingConvoy;

/// <summary>
/// N dedicated threads each run the workload in a loop: a warm-up phase, then a measured window.
/// A convoy on the inline-tracking lock looks like this: many threads inside the JIT, a long JIT
/// time per method, idle cores, and almost no *managed* lock contention.
/// </summary>
internal static class ThroughputRunner
{
    private const int PhaseWarmup = 0;
    private const int PhaseMeasure = 1;
    private const int PhaseStop = 2;
    private const double ProgressSeconds = 5;

    private static int s_phase;

    public static int Run(Options options)
    {
        Workload workload = Workload.Create(options.Workload, options.Inlinees);
        workload.Validate();

        Console.WriteLine(
            $"mode=throughput workload={workload.Name} concurrency={options.Concurrency} " +
            $"warmup={options.WarmupSeconds}s duration={options.DurationSeconds}s preload={options.Preload}");

        // Retained until the end of the run: the preloaded delegates keep their dynamic methods alive.
        object[]? preloaded = options.Preload > 0 ? Preload(workload, options.Preload) : null;

        Volatile.Write(ref s_phase, PhaseWarmup);
        using var start = new ManualResetEventSlim(initialState: false);
        var workers = new Worker[options.Concurrency];
        var threads = new Thread[options.Concurrency];
        for (int i = 0; i < workers.Length; i++)
        {
            workers[i] = new Worker(workload, start);
            threads[i] = new Thread(workers[i].Run) { IsBackground = true, Name = $"worker-{i}" };
            threads[i].Start();
        }

        var progress = new Progress(workers);
        start.Set();

        RunFor(options.WarmupSeconds, "warmup", progress);
        Volatile.Write(ref s_phase, PhaseMeasure);
        Snapshot begin = Snapshot.Take();
        var stagesBegin = StageTimers.Read();

        RunFor(options.DurationSeconds, "measure", progress);
        Volatile.Write(ref s_phase, PhaseStop);
        Snapshot end = Snapshot.Take();
        var stagesEnd = StageTimers.Read();

        foreach (Thread thread in threads)
        {
            thread.Join();
        }

        GC.KeepAlive(preloaded);
        return Report(options, workload, workers, begin, end, stagesBegin, stagesEnd);
    }

    private static object[] Preload(Workload workload, int count)
    {
        int parallelism = Environment.ProcessorCount;
        Console.WriteLine(
            $"preload: compiling and retaining {count:N0} calls (~{(long)count * workload.RetainedDynamicMethodsPerCall:N0} " +
            $"live dynamic methods) on {parallelism} threads ...");
        long t0 = Stopwatch.GetTimestamp();
        var retained = new object[count];
        Parallel.For(0, count, new ParallelOptions { MaxDegreeOfParallelism = parallelism }, i => retained[i] = workload.Execute());
        Console.WriteLine($"preload: done in {Stopwatch.GetElapsedTime(t0).TotalSeconds:0.0} s");
        return retained;
    }

    private static void RunFor(double seconds, string phase, Progress progress)
    {
        long phaseStart = Stopwatch.GetTimestamp();
        while (true)
        {
            double remaining = seconds - Stopwatch.GetElapsedTime(phaseStart).TotalSeconds;
            if (remaining <= 0)
            {
                return;
            }

            double due = progress.SecondsUntilDue;
            if (due <= 0)
            {
                progress.Print(phase);
                continue;
            }

            Thread.Sleep(TimeSpan.FromSeconds(Math.Min(remaining, due)));
        }
    }

    private static int Report(Options options, Workload workload,     Worker[] workers, Snapshot begin, Snapshot end,
            (long Build, long Compile, long Invoke) stagesBegin, (long Build, long Compile, long Invoke) stagesEnd)
    {
        double seconds = begin.SecondsUntil(end);
        long[] latencies = workers.SelectMany(w => w.Latencies).ToArray();
        Array.Sort(latencies);
        long calls = latencies.Length;
        long errors = workers.Sum(w => w.Errors);

        long jitMethods = end.JitMethods - begin.JitMethods;
        double jitMs = (end.JitTime - begin.JitTime).TotalMilliseconds;
        double cpuMs = (end.CpuTime - begin.CpuTime).TotalMilliseconds;
        long contentions = end.MonitorContentions - begin.MonitorContentions;

        double callsPerSecond = calls / seconds;
        double p50 = Percentile(latencies, 50);
        double p99 = Percentile(latencies, 99);
        double max = calls > 0 ? ToMilliseconds(latencies[^1]) : double.NaN;
        double methodsPerCall = (double)jitMethods / calls;
        double jitMsPerMethod = jitMs / jitMethods;
        double jitThreads = jitMs / 1000 / seconds;
        double coresBusy = cpuMs / 1000 / seconds;
        double cpuMsPerCall = cpuMs / calls;
        double StageMs(long ticks) => ToMilliseconds(ticks) / calls;
        double buildMs = StageMs(stagesEnd.Build - stagesBegin.Build);
        double compileMs = StageMs(stagesEnd.Compile - stagesBegin.Compile);
        double invokeMs = StageMs(stagesEnd.Invoke - stagesBegin.Invoke);

        Console.WriteLine();
        Console.WriteLine($"measured window  : {seconds:0.0} s, {options.Concurrency} threads, workload={workload.Name}, {RuntimeEnvironment.KnobName}={RuntimeEnvironment.RejitOnAttach}");
        Console.WriteLine($"calls            : {calls:N0} ({callsPerSecond:N1}/s), errors: {errors}");
        Console.WriteLine($"latency          : p50 {p50:0.00} ms, p99 {p99:0.00} ms, max {max:0.00} ms");
        Console.WriteLine($"JIT              : {jitMethods:N0} methods compiled ({methodsPerCall:0.00} per call), {jitMsPerMethod:0.00} ms JIT time per method");
        Console.WriteLine($"threads in JIT   : {jitThreads:0.0} on average (JIT time / wall time)");
        Console.WriteLine($"CPU              : {coresBusy:0.0} of {Environment.ProcessorCount} cores busy, {cpuMsPerCall:0.00} ms CPU per call");
        Console.WriteLine($"Monitor          : {contentions:N0} contentions ({contentions / seconds:N1}/s). Counts managed locks only; the runtime's native locks are not included");
        Console.WriteLine($"GC               : gen0 {end.Gen0 - begin.Gen0}, gen1 {end.Gen1 - begin.Gen1}, gen2 {end.Gen2 - begin.Gen2}");
        Console.WriteLine();
        Console.WriteLine(
            "To read this: with a convoy on the inline-tracking lock, most threads are inside the JIT, JIT time per method is far above " +
            "its single-thread cost, and cores sit idle, yet the Monitor count stays near zero. Compare with " +
            $"{RuntimeEnvironment.KnobName}=0 on the same binary (scripts/run-ab.ps1 or scripts/run-ab.sh).");

        Console.WriteLine(new ResultLine("RESULT")
            .Add("mode", "throughput")
            .Add("workload", workload.Name)
            .Add("inlinees", options.Inlinees)
            .Add("concurrency", options.Concurrency)
            .Add("rejit_on_attach", RuntimeEnvironment.RejitOnAttach)
            .Add("preload", options.Preload)
            .Add("duration_s", seconds, "0.00")
            .Add("calls", calls)
            .Add("calls_per_s", callsPerSecond, "0.0")
            .Add("p50_ms", p50)
            .Add("p99_ms", p99)
            .Add("max_ms", max)
            .Add("jit_methods", jitMethods)
            .Add("methods_per_call", methodsPerCall, "0.00")
            .Add("jit_ms_per_method", jitMsPerMethod)
            .Add("jit_threads", jitThreads, "0.00")
            .Add("cores_busy", coresBusy, "0.00")
            .Add("cpu_ms_per_call", cpuMsPerCall)
            .Add("monitor_contentions", contentions)
            .Add("monitor_contentions_per_s", contentions / seconds, "0.0")
            .Add("gen0", end.Gen0 - begin.Gen0)
            .Add("gen1", end.Gen1 - begin.Gen1)
            .Add("gen2", end.Gen2 - begin.Gen2)
            .Add("stage_build_ms", buildMs, "0.0000")
            .Add("stage_compile_ms", compileMs, "0.0000")
            .Add("stage_invoke_ms", invokeMs, "0.0000")
            .Add("errors", errors));

        foreach (Worker worker in workers)
        {
            if (worker.FirstError is { } error)
            {
                Console.Error.WriteLine($"error: {error}");
                break;
            }
        }

        return errors == 0 && calls > 0 ? 0 : 1;
    }

    // Nearest-rank percentile over sorted Stopwatch ticks, in milliseconds.
    private static double Percentile(long[] sorted, double percentile)
    {
        if (sorted.Length == 0)
        {
            return double.NaN;
        }

        int rank = (int)Math.Ceiling(percentile / 100 * sorted.Length);
        return ToMilliseconds(sorted[Math.Clamp(rank - 1, 0, sorted.Length - 1)]);
    }

    private static double ToMilliseconds(long ticks) => ticks * 1000.0 / Stopwatch.Frequency;

    private sealed class Worker(Workload workload, ManualResetEventSlim start)
    {
        private long _calls;

        public List<long> Latencies { get; } = new(capacity: 4096);

        public long Errors { get; private set; }

        public Exception? FirstError { get; private set; }

        public long Calls => Interlocked.Read(ref _calls);

        public void Run()
        {
            start.Wait();
            while (Volatile.Read(ref s_phase) != PhaseStop)
            {
                long t0 = Stopwatch.GetTimestamp();
                try
                {
                    _ = workload.Execute();
                }
                catch (Exception ex)
                {
                    Errors++;
                    FirstError ??= ex;
                    return;
                }

                long elapsed = Stopwatch.GetTimestamp() - t0;
                Interlocked.Increment(ref _calls);

                // A call counts towards the measured window if it completes inside the window.
                if (Volatile.Read(ref s_phase) == PhaseMeasure)
                {
                    Latencies.Add(elapsed);
                }
            }
        }
    }

    private sealed class Progress(Worker[] workers)
    {
        private readonly long _origin = Stopwatch.GetTimestamp();
        private Snapshot _last = Snapshot.Take();
        private long _lastCalls;

        public double SecondsUntilDue => ProgressSeconds - Stopwatch.GetElapsedTime(_last.Timestamp).TotalSeconds;

        public void Print(string phase)
        {
            Snapshot now = Snapshot.Take();
            long calls = workers.Sum(w => w.Calls);
            double seconds = _last.SecondsUntil(now);
            Console.WriteLine(
                $"  [{phase,-7} {Stopwatch.GetElapsedTime(_origin).TotalSeconds,6:0.0}s] " +
                $"{(calls - _lastCalls) / seconds,10:N1} calls/s " +
                $"{(now.JitTime - _last.JitTime).TotalSeconds / seconds,6:0.0} threads in JIT " +
                $"{(now.CpuTime - _last.CpuTime).TotalSeconds / seconds,6:0.0} cores busy");
            _last = now;
            _lastCalls = calls;
        }
    }
}
