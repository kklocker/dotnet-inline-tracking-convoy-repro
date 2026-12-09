using System.Diagnostics;
using System.Linq.Expressions;
using System.Reflection;
using System.Reflection.Emit;
using System.Runtime.CompilerServices;

namespace InlineTrackingConvoy;

/// <summary>
/// Compiles an expression tree that calls <c>k</c> distinct tiny static methods, each of which the JIT inlines.
/// <c>k</c> is a dial for how many inlining records one compiled method adds; <c>k = 0</c> keeps the compile
/// cost but records none.
/// </summary>
internal sealed class InlineesWorkload : Workload
{
    public const int MaxInlinees = 64;

    private static readonly MethodInfo[] s_methods = Enumerable.Range(0, MaxInlinees)
        .Select(i => typeof(Tiny).GetMethod($"F{i}", BindingFlags.Public | BindingFlags.Static)!)
        .ToArray();

    public static IReadOnlyList<MethodInfo> Methods => s_methods;

    private readonly int _inlinees;
    private readonly bool _compile;

    // When false, only the expression tree is built (no Compile, no JIT): a managed-allocation control.
    public InlineesWorkload(int inlinees, bool compile = true)
    {
        _compile = compile;
        if (inlinees is < 0 or > MaxInlinees)
        {
            throw new ArgumentOutOfRangeException(nameof(inlinees), inlinees, $"expected 0..{MaxInlinees}");
        }

        _inlinees = inlinees;
    }

    public override WorkloadKind Kind => _compile ? WorkloadKind.Inlinees : WorkloadKind.Build;

    public override int RetainedDynamicMethodsPerCall => _compile ? 1 : 0;

    public override object Execute()
    {
        long t0 = Stopwatch.GetTimestamp();
        Expression<Func<int, int>> tree = Build();
        long t1 = Stopwatch.GetTimestamp();
        if (!_compile)
        {
            StageTimers.Add(t1 - t0, 0, 0);
            return tree;
        }

        Func<int, int> f = tree.Compile();
        long t2 = Stopwatch.GetTimestamp();
        GC.KeepAlive(f(1));
        long t3 = Stopwatch.GetTimestamp();
        StageTimers.Add(t1 - t0, t2 - t1, t3 - t2);
        return f;
    }

    public override void Validate()
    {
        // F_i(x) = x + i, so the sum over i < k at x = 1 is k + k(k-1)/2.
        int k = _inlinees;
        Check(Build().Compile()(1) == (k == 0 ? 1 : k + (k * (k - 1) / 2)), "inlinee sum");
    }

    private Expression<Func<int, int>> Build()
    {
        ParameterExpression x = Expression.Parameter(typeof(int), "x");
        Expression body = _inlinees == 0 ? x : Expression.Call(s_methods[0], x);
        for (int i = 1; i < _inlinees; i++)
        {
            body = Expression.Add(body, Expression.Call(s_methods[i], x));
        }

        return Expression.Lambda<Func<int, int>>(body, x);
    }
}

/// <summary>Cumulative Stopwatch ticks spent per stage of an inlinees call, summed over all threads.</summary>
internal static class StageTimers
{
    private static long s_build, s_compile, s_invoke;

    public static void Add(long build, long compile, long invoke)
    {
        Interlocked.Add(ref s_build, build);
        Interlocked.Add(ref s_compile, compile);
        Interlocked.Add(ref s_invoke, invoke);
    }

    public static (long Build, long Compile, long Invoke) Read() =>
        (Interlocked.Read(ref s_build), Interlocked.Read(ref s_compile), Interlocked.Read(ref s_invoke));
}

/// <summary>
/// The same method as <see cref="InlineesWorkload"/>, emitted directly with System.Reflection.Emit (no expression
/// library). Stages are recorded as: create + emit IL, CreateDelegate (the runtime compiles the method), first invoke.
/// </summary>
internal sealed class DynMethodWorkload : Workload
{
    private readonly int _inlinees;

    public DynMethodWorkload(int inlinees)
    {
        if (inlinees is < 0 or > InlineesWorkload.MaxInlinees)
        {
            throw new ArgumentOutOfRangeException(nameof(inlinees), inlinees, $"expected 0..{InlineesWorkload.MaxInlinees}");
        }

        _inlinees = inlinees;
    }

    public override WorkloadKind Kind => WorkloadKind.DynMethod;

    public override int RetainedDynamicMethodsPerCall => 1;

    public override object Execute()
    {
        long t0 = Stopwatch.GetTimestamp();
        var method = new DynamicMethod("dyn", typeof(int), [typeof(int)], typeof(DynMethodWorkload).Module, skipVisibility: true);
        ILGenerator il = method.GetILGenerator();
        il.Emit(OpCodes.Ldarg_0);
        if (_inlinees > 0)
        {
            il.Emit(OpCodes.Call, InlineesWorkload.Methods[0]);
            for (int i = 1; i < _inlinees; i++)
            {
                il.Emit(OpCodes.Ldarg_0);
                il.Emit(OpCodes.Call, InlineesWorkload.Methods[i]);
                il.Emit(OpCodes.Add);
            }
        }

        il.Emit(OpCodes.Ret);
        long t1 = Stopwatch.GetTimestamp();
        var f = (Func<int, int>)method.CreateDelegate(typeof(Func<int, int>));
        long t2 = Stopwatch.GetTimestamp();
        GC.KeepAlive(f(1));
        long t3 = Stopwatch.GetTimestamp();
        StageTimers.Add(t1 - t0, t2 - t1, t3 - t2);
        return f;
    }

    public override void Validate()
    {
        int k = _inlinees;
        Check(((Func<int, int>)Execute())(1) == (k == 0 ? 1 : k + (k * (k - 1) / 2)), "inlinee sum");
    }
}

/// <summary>
/// The same method as <see cref="DynMethodWorkload"/>, but defined as a static method on a type in a new
/// non-collectible AssemblyBuilder, so the runtime loads it as an ordinary method rather than a dynamic one.
/// Stages are recorded as: define assembly + type + emit IL, CreateType + delegate, first invoke.
/// </summary>
internal sealed class AsmBuilderWorkload : Workload
{
    private static int s_counter;

    private readonly int _inlinees;

    public AsmBuilderWorkload(int inlinees)
    {
        if (inlinees is < 0 or > InlineesWorkload.MaxInlinees)
        {
            throw new ArgumentOutOfRangeException(nameof(inlinees), inlinees, $"expected 0..{InlineesWorkload.MaxInlinees}");
        }

        _inlinees = inlinees;
    }

    public override WorkloadKind Kind => WorkloadKind.AsmBuilder;

    public override int RetainedDynamicMethodsPerCall => 1;

    public override object Execute()
    {
        long t0 = Stopwatch.GetTimestamp();
        string name = "asm" + Interlocked.Increment(ref s_counter);
        AssemblyBuilder asm = AssemblyBuilder.DefineDynamicAssembly(new AssemblyName(name), AssemblyBuilderAccess.Run);
        TypeBuilder type = asm.DefineDynamicModule(name).DefineType("T", TypeAttributes.Public | TypeAttributes.Class);
        MethodBuilder mb = type.DefineMethod("M", MethodAttributes.Public | MethodAttributes.Static, typeof(int), [typeof(int)]);
        ILGenerator il = mb.GetILGenerator();
        il.Emit(OpCodes.Ldarg_0);
        if (_inlinees > 0)
        {
            il.Emit(OpCodes.Call, InlineesWorkload.Methods[0]);
            for (int i = 1; i < _inlinees; i++)
            {
                il.Emit(OpCodes.Ldarg_0);
                il.Emit(OpCodes.Call, InlineesWorkload.Methods[i]);
                il.Emit(OpCodes.Add);
            }
        }

        il.Emit(OpCodes.Ret);
        long t1 = Stopwatch.GetTimestamp();
        Type created = type.CreateType();
        var f = (Func<int, int>)created.GetMethod("M")!.CreateDelegate(typeof(Func<int, int>));
        long t2 = Stopwatch.GetTimestamp();
        GC.KeepAlive(f(1));
        long t3 = Stopwatch.GetTimestamp();
        StageTimers.Add(t1 - t0, t2 - t1, t3 - t2);
        return f;
    }

    public override void Validate()
    {
        int k = _inlinees;
        Check(((Func<int, int>)Execute())(1) == (k == 0 ? 1 : k + (k * (k - 1) / 2)), "inlinee sum");
    }
}

/// <summary>
/// Pure integer arithmetic: no allocation and no JIT after warm-up. Shows how far the machine itself scales.
/// </summary>
internal sealed class ComputeWorkload : Workload
{
    public override WorkloadKind Kind => WorkloadKind.Compute;

    public override int RetainedDynamicMethodsPerCall => 0;

    public override object Execute()
    {
        uint h = 2166136261;
        for (int i = 0; i < 300_000; i++)
        {
            h = (h ^ (uint)i) * 16777619;
        }

        return h == 0 ? "zero" : string.Empty;
    }

    public override void Validate() => Check(Execute() is string, "compute result");
}

#pragma warning disable CA1707, IDE1006
public static class Tiny
{
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F0(int x) => x + 0;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F1(int x) => x + 1;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F2(int x) => x + 2;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F3(int x) => x + 3;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F4(int x) => x + 4;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F5(int x) => x + 5;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F6(int x) => x + 6;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F7(int x) => x + 7;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F8(int x) => x + 8;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F9(int x) => x + 9;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F10(int x) => x + 10;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F11(int x) => x + 11;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F12(int x) => x + 12;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F13(int x) => x + 13;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F14(int x) => x + 14;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F15(int x) => x + 15;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F16(int x) => x + 16;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F17(int x) => x + 17;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F18(int x) => x + 18;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F19(int x) => x + 19;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F20(int x) => x + 20;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F21(int x) => x + 21;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F22(int x) => x + 22;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F23(int x) => x + 23;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F24(int x) => x + 24;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F25(int x) => x + 25;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F26(int x) => x + 26;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F27(int x) => x + 27;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F28(int x) => x + 28;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F29(int x) => x + 29;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F30(int x) => x + 30;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F31(int x) => x + 31;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F32(int x) => x + 32;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F33(int x) => x + 33;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F34(int x) => x + 34;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F35(int x) => x + 35;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F36(int x) => x + 36;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F37(int x) => x + 37;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F38(int x) => x + 38;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F39(int x) => x + 39;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F40(int x) => x + 40;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F41(int x) => x + 41;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F42(int x) => x + 42;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F43(int x) => x + 43;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F44(int x) => x + 44;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F45(int x) => x + 45;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F46(int x) => x + 46;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F47(int x) => x + 47;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F48(int x) => x + 48;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F49(int x) => x + 49;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F50(int x) => x + 50;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F51(int x) => x + 51;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F52(int x) => x + 52;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F53(int x) => x + 53;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F54(int x) => x + 54;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F55(int x) => x + 55;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F56(int x) => x + 56;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F57(int x) => x + 57;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F58(int x) => x + 58;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F59(int x) => x + 59;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F60(int x) => x + 60;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F61(int x) => x + 61;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F62(int x) => x + 62;
    [MethodImpl(MethodImplOptions.AggressiveInlining)] public static int F63(int x) => x + 63;
}
