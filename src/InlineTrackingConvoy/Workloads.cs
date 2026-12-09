namespace InlineTrackingConvoy;

internal enum WorkloadKind
{
    Compile,
    Queryable,
    Inlinees,
    Build,
    Compute,
    DynMethod,
    AsmBuilder,
}

/// <summary>
/// One "call" does what an app might do per request: build and compile a projection, then run it.
/// </summary>
internal abstract class Workload
{
    public abstract WorkloadKind Kind { get; }

    /// <summary>Approximate number of dynamic methods kept alive by the object that <see cref="Execute"/> returns.</summary>
    public abstract int RetainedDynamicMethodsPerCall { get; }

    public string Name => Kind.ToString().ToLowerInvariant();

    /// <summary>
    /// Executes one call. Returns an object that keeps the compiled delegates (and so their dynamic
    /// methods) reachable, so callers can choose to retain it.
    /// </summary>
    public abstract object Execute();

    /// <summary>Throws if the workload does not produce the expected result.</summary>
    public abstract void Validate();

    public static Workload Create(WorkloadKind kind, int inlinees = 16) => kind switch
    {
        WorkloadKind.Compile => new CompileWorkload(),
        WorkloadKind.Queryable => new QueryableWorkload(),
        WorkloadKind.Inlinees => new InlineesWorkload(inlinees),
        WorkloadKind.Build => new InlineesWorkload(inlinees, compile: false),
        WorkloadKind.Compute => new ComputeWorkload(),
        WorkloadKind.DynMethod => new DynMethodWorkload(inlinees),
        WorkloadKind.AsmBuilder => new AsmBuilderWorkload(inlinees),
        _ => throw new ArgumentOutOfRangeException(nameof(kind), kind, null),
    };

    protected static void Check(bool condition, string what)
    {
        if (!condition)
        {
            throw new InvalidOperationException($"Workload self-check failed: {what}.");
        }
    }
}

/// <summary>
/// <c>Expression&lt;Func&lt;Order, OrderDto&gt;&gt;.Compile()</c> per call, plus one invocation. The invocation also
/// JIT-compiles the nested Lines lambda, so each call compiles two dynamic methods.
/// </summary>
internal sealed class CompileWorkload : Workload
{
    private readonly Order _order = SampleData.CreateOrders(1)[0];

    public override WorkloadKind Kind => WorkloadKind.Compile;

    public override int RetainedDynamicMethodsPerCall => 2;

    public override object Execute()
    {
        Func<Order, OrderDto> map = Projections.OrderToDto.Compile();
        GC.KeepAlive(map(_order));
        return map;
    }

    public override void Validate()
    {
        OrderDto dto = Projections.OrderToDto.Compile()(_order);
        Check(
            dto.Id == _order.Id
            && dto.CustomerName == _order.Customer.Name
            && dto.CustomerCity == _order.Customer.Address.City
            && dto.ShippingCity == _order.ShippingAddress.City
            && dto.LineCount == _order.Lines.Count,
            "flattened members");

        OrderLine line = _order.Lines[0];
        Check(
            dto.Lines is { Count: > 0 } lines
            && lines.Count == _order.Lines.Count
            && lines[0].Sku == line.Product.Sku
            && lines[0].LineTotal == (line.Quantity * line.UnitPrice) - line.Discount,
            "nested collection");
    }
}

/// <summary>
/// An in-memory <see cref="IQueryable{T}"/> per call:
/// <c>list.AsQueryable().Where(..).Select(projection).ToList()</c>, the shape of a mapper's ProjectTo
/// over a list. Each execution makes <see cref="EnumerableQuery{T}"/> rewrite the tree and call
/// <c>Expression.Compile()</c>. The Where and Select lambdas, and the nested Lines lambda, become
/// separate dynamic methods, compiled at run time through DynamicMethod.CreateDelegate. That is about
/// four JIT compilations per call.
/// </summary>
internal sealed class QueryableWorkload : Workload
{
    private readonly List<Order> _orders = SampleData.CreateOrders(8);

    public override WorkloadKind Kind => WorkloadKind.Queryable;

    public override int RetainedDynamicMethodsPerCall => 3;

    public override object Execute()
    {
        IQueryable<OrderDto> query = Query();
        GC.KeepAlive(query.ToList());

        // After enumeration, EnumerableQuery caches the compiled enumerable, which references
        // the Where/Select delegates.
        return query;
    }

    public override void Validate()
    {
        List<OrderDto> result = Query().ToList();
        int expected = _orders.Count(o => o.IsActive);
        Check(result.Count == expected && expected > 0, "Where filter");
        Check(result.TrueForAll(d => d.IsActive && d.Lines is { Count: > 0 } && d.CustomerName is not null), "projection");
    }

    private IQueryable<OrderDto> Query() =>
        _orders.AsQueryable().Where(o => o.IsActive).Select(Projections.OrderToDto);
}
