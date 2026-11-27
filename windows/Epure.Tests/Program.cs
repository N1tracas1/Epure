using Epure.Tests;

if (args is ["shots", var folder, ..])
{
    Shots.Run(folder, args.ElementAtOrDefault(2) ?? "fr");
    return 0;
}
return Checks.Run();
