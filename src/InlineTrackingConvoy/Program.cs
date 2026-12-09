using System.Globalization;
using InlineTrackingConvoy;

CultureInfo.DefaultThreadCurrentCulture = CultureInfo.InvariantCulture;
CultureInfo.CurrentCulture = CultureInfo.InvariantCulture;

Options options;
try
{
    options = Options.Parse(args);
}
catch (OptionsException ex)
{
    Console.Error.WriteLine($"error: {ex.Message}");
    Console.Error.WriteLine();
    Console.Error.WriteLine(Options.Usage);
    return 2;
}

if (options.ShowHelp)
{
    Console.WriteLine(Options.Usage);
    return 0;
}

options.ApplyPriority();
RuntimeEnvironment.PrintHeader();

return options.Mode switch
{
    RunMode.Throughput => ThroughputRunner.Run(options),
    RunMode.Hwm => HwmRunner.Run(options),
    _ => throw new InvalidOperationException($"unknown mode {options.Mode}"),
};
