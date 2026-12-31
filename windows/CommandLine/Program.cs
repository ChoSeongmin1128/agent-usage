using System.Reflection;
using AgentUsage;

var version = Assembly.GetExecutingAssembly().GetName().Version!.ToString(3);
var paths = AppPaths.Current;
return new UsageCore(paths.Usage, new WindowsHost(paths)).Run(args, version);
