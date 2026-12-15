// Asks Claude and Codex what they know right now. Ported from ClaudeLiveUsage and
// CodexLiveUsage in apps/macos/Sources/QuotaWatcher.swift.
//
//   Claude  the usage endpoint, with the token Claude Code saved when it signed in. Claude Code stays
//           the only thing that writes that sign-in; Bitling reads it and, when it has lapsed, starts
//           `claude -p /usage` so Claude Code renews it. Asked every 5 minutes.
//   Codex   `codex app-server`, asked for account/rateLimits/read over its JSON-RPC lines.
//           Codex answers with its own sign-in, so no credential passes through Bitling.
//
// Both block until the tool answers: call them off the UI thread.
using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Text;
using System.Text.Json.Nodes;

namespace Bitling.Usage;

/// <summary>Outcomes only, so a failing feed can be diagnosed: never a token, a header or a response body.</summary>
static class UsageLog
{
    private static readonly object Gate = new();
    private static readonly string Directory =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Bitling", "Logs");

    public static void Write(string line)
    {
        try
        {
            lock (Gate)
            {
                System.IO.Directory.CreateDirectory(Directory);
                var file = Path.Combine(Directory, "usage.log");
                if (File.Exists(file) && new FileInfo(file).Length > 64_000) File.Delete(file);
                File.AppendAllText(file, $"{DateTimeOffset.UtcNow:yyyy-MM-ddTHH:mm:ssZ} {line}{Environment.NewLine}");
            }
        }
        catch { /* logging is a diagnostic aid, never a reason to fail a reading */ }
    }
}

static class CommandFinder
{
    private static readonly string[] Extensions = { ".exe", ".cmd", ".bat" };

    /// <summary>The first <paramref name="name"/>.exe/.cmd/.bat in the extra folders, then on PATH.</summary>
    public static string? Find(string name, IEnumerable<string> extraDirectories)
    {
        var onPath = (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries);
        foreach (var raw in extraDirectories.Concat(onPath))
        {
            var directory = raw.Trim().Trim('"');
            if (directory.Length == 0) continue;
            foreach (var extension in Extensions)
            {
                try
                {
                    var candidate = Path.Combine(directory, name + extension);
                    if (File.Exists(candidate)) return candidate;
                }
                catch (ArgumentException) { /* a malformed PATH entry */ }
            }
        }
        return null;
    }

    /// <summary>npm and the native installers put .cmd shims on PATH, and those only run through cmd.exe.</summary>
    public static ProcessStartInfo StartInfo(string path, params string[] arguments)
    {
        var isShim = path.EndsWith(".cmd", StringComparison.OrdinalIgnoreCase) || path.EndsWith(".bat", StringComparison.OrdinalIgnoreCase);
        var info = new ProcessStartInfo
        {
            FileName = isShim ? "cmd.exe" : path,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            WorkingDirectory = Path.GetTempPath(),
        };
        if (isShim) { info.ArgumentList.Add("/c"); info.ArgumentList.Add(path); }
        foreach (var argument in arguments) info.ArgumentList.Add(argument);
        return info;
    }
}

static class ClaudeLiveUsage
{
    private static readonly Uri Endpoint = new("https://api.anthropic.com/api/oauth/usage");
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(20) };
    private static DateTime _lastRenewal = DateTime.MinValue;
    private static readonly object RenewalGate = new();

    private static IEnumerable<string> ExtraDirectories()
    {
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        yield return Path.Combine(home, ".local", "bin");
        yield return Path.Combine(home, ".claude", "local");
        yield return Path.Combine(appData, "npm");
    }

    public static string? ClaudePath => CommandFinder.Find("claude", ExtraDirectories());

    /// <summary>Opens a console running `claude auth login`: signing in is the one step only the user can do.</summary>
    public static void StartSignIn()
    {
        var path = ClaudePath;
        if (path is null) return;
        try
        {
            Process.Start(new ProcessStartInfo("cmd.exe") { Arguments = $"/k \"\"{path}\" auth login\"", UseShellExecute = true });
        }
        catch (Exception) { UsageLog.Write("claude: could not open a console for the sign-in"); }
    }

    // Claude Code keeps its sign-in in a plain file under its config folder on Windows, and renews
    // it whenever it starts, so Bitling only ever reads it and never writes a credential.
    private static string CredentialsPath() => Path.Combine(
        Environment.GetEnvironmentVariable("CLAUDE_CONFIG_DIR") is { Length: > 0 } custom
            ? custom
            : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".claude"),
        ".credentials.json");

    private static string? ReadCredentials()
    {
        try { return File.ReadAllText(CredentialsPath()); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    public static LiveResult Fetch()
    {
        var first = Attempt(DateTimeOffset.Now);
        if (first.Failure != LiveFailure.NotSignedIn) return first;
        // The token lasts about 8 hours and only Claude Code renews it. Have Claude Code do so now,
        // then try once more with the token it wrote back.
        return RenewSignIn() ? Attempt(DateTimeOffset.Now) : first;
    }

    private static LiveResult Attempt(DateTimeOffset now)
    {
        string token;
        var signIn = ClaudeSignIn.Parse(ReadCredentials(), now);
        switch (signIn.Kind)
        {
            case ClaudeSignInKind.Token: token = signIn.Token!; break;
            case ClaudeSignInKind.Expired:
                UsageLog.Write("claude: the sign-in token has expired");
                return LiveResult.Fail(LiveFailure.NotSignedIn);
            case ClaudeSignInKind.SignedOut:
                UsageLog.Write("claude: Claude Code is signed out; run claude auth login");
                return LiveResult.Fail(LiveFailure.SignedOut);
            default:
                UsageLog.Write("claude: could not read the Claude Code sign-in file");
                return LiveResult.Fail(LiveFailure.NotSignedIn);
        }

        using var request = new HttpRequestMessage(HttpMethod.Get, Endpoint);
        request.Headers.TryAddWithoutValidation("Authorization", $"Bearer {token}");
        request.Headers.TryAddWithoutValidation("anthropic-beta", "oauth-2025-04-20");
        request.Headers.TryAddWithoutValidation("User-Agent", "Bitling");
        HttpResponseMessage response;
        string body;
        try
        {
            response = Http.Send(request);
            using (response) body = response.Content.ReadAsStringAsync().GetAwaiter().GetResult();
        }
        catch (Exception e) when (e is HttpRequestException or TaskCanceledException or IOException)
        {
            UsageLog.Write("claude: the usage endpoint did not answer");
            return LiveResult.Fail(LiveFailure.ClaudeSilent);
        }
        var status = (int)response.StatusCode;
        if (status != 200)
        {
            UsageLog.Write($"claude: the usage endpoint answered HTTP {status}");
            return LiveResult.Fail(status is 401 or 403 ? LiveFailure.NotSignedIn : LiveFailure.ClaudeSilent);
        }
        if (ClaudeEndpointParser.Parse(body, now) is not { } reading)
        {
            UsageLog.Write("claude: the usage endpoint answered without a weekly figure");
            return LiveResult.Fail(LiveFailure.ClaudeSilent);
        }
        UsageLog.Write($"claude: live week {reading.Weekly?.UsedPercent}%");
        return LiveResult.Ok(reading);
    }

    /// <summary>A print-mode run of a local slash command starts Claude Code, which renews its own sign-in,
    /// without a model turn. At most once every 10 minutes, so a real sign-out does not relaunch Claude on every poll.</summary>
    private static bool RenewSignIn()
    {
        lock (RenewalGate)
        {
            if (DateTime.UtcNow - _lastRenewal < TimeSpan.FromMinutes(10)) return false;
            _lastRenewal = DateTime.UtcNow;
        }
        var path = ClaudePath;
        if (path is null)
        {
            UsageLog.Write("claude: cannot renew the sign-in, the claude command was not found");
            return false;
        }
        // BITLING_PROBE tells Bitling's own Claude hooks to ignore this run.
        var info = CommandFinder.StartInfo(path, "-p", "/usage", "--no-session-persistence");
        info.Environment["BITLING_PROBE"] = "1";
        Process process;
        try { process = Process.Start(info) ?? throw new InvalidOperationException(); }
        catch (Exception)
        {
            UsageLog.Write("claude: could not start claude to renew the sign-in");
            return false;
        }
        using (process)
        {
            process.StandardInput.Close();
            _ = process.StandardOutput.ReadToEndAsync(); // drained so a chatty child cannot block on a full pipe
            _ = process.StandardError.ReadToEndAsync();
            if (!process.WaitForExit(60_000))
            {
                try { process.Kill(entireProcessTree: true); } catch { /* it exited meanwhile */ }
                UsageLog.Write("claude: renewing the sign-in took too long and was stopped");
                return false;
            }
        }
        UsageLog.Write("claude: asked Claude Code to renew its sign-in");
        return true;
    }
}

static class CodexLiveUsage
{
    /// <summary>Collects a child's output a line at a time so a reader can wait for one answer with a timeout.</summary>
    private sealed class LineCollector
    {
        private readonly object _gate = new();
        private readonly List<JsonObject> _objects = new();

        public void Add(string line)
        {
            JsonObject? parsed;
            try { parsed = JsonNode.Parse(line) as JsonObject; } catch (System.Text.Json.JsonException) { return; }
            if (parsed is null) return;
            lock (_gate) { _objects.Add(parsed); Monitor.PulseAll(_gate); }
        }

        /// <summary>The next JSON object that carries <paramref name="id"/>, or null if none arrives in time.</summary>
        public JsonObject? Next(int id, DateTime deadlineUtc)
        {
            lock (_gate)
            {
                while (true)
                {
                    var match = _objects.FirstOrDefault(o => o["id"] is JsonValue v && v.TryGetValue<int>(out var value) && value == id);
                    if (match is not null) return match;
                    var remaining = deadlineUtc - DateTime.UtcNow;
                    if (remaining <= TimeSpan.Zero) return null;
                    Monitor.Wait(_gate, remaining);
                }
            }
        }
    }

    private static IEnumerable<string> ExtraDirectories()
    {
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        yield return Path.Combine(home, ".local", "bin");
        yield return Path.Combine(home, ".codex", "packages", "standalone", "current", "bin");
        yield return Path.Combine(appData, "npm");
    }

    public static LiveResult Fetch()
    {
        var path = CommandFinder.Find("codex", ExtraDirectories());
        if (path is null) return LiveResult.Fail(LiveFailure.CodexMissing);
        Process process;
        try { process = Process.Start(CommandFinder.StartInfo(path, "app-server")) ?? throw new InvalidOperationException(); }
        catch (Exception) { return LiveResult.Fail(LiveFailure.CodexMissing); }

        using (process)
        {
            var collector = new LineCollector();
            _ = Task.Run(async () =>
            {
                try
                {
                    string? line;
                    while ((line = await process.StandardOutput.ReadLineAsync()) is not null) collector.Add(line);
                }
                catch { /* the process ended */ }
            });
            _ = process.StandardError.ReadToEndAsync();

            try
            {
                bool Send(JsonObject message)
                {
                    try { process.StandardInput.WriteLine(message.ToJsonString()); return true; }
                    catch (IOException) { return false; } // the child already exited
                }

                var deadline = DateTime.UtcNow.AddSeconds(20);
                Send(new JsonObject
                {
                    ["method"] = "initialize", ["id"] = 0,
                    ["params"] = new JsonObject { ["clientInfo"] = new JsonObject { ["name"] = "bitling", ["title"] = "Bitling", ["version"] = "1" } },
                });
                if (collector.Next(0, deadline) is null) return LiveResult.Fail(LiveFailure.CodexSilent);
                Send(new JsonObject { ["method"] = "initialized" });
                Send(new JsonObject { ["method"] = "account/rateLimits/read", ["id"] = 1 });
                if (collector.Next(1, deadline) is not { } answer) return LiveResult.Fail(LiveFailure.CodexSilent);
                if (answer["result"] is not JsonObject result) return LiveResult.Fail(LiveFailure.CodexNotSignedIn);
                var reading = CodexUsageParser.Parse(result, DateTimeOffset.Now);
                return reading is null ? LiveResult.Fail(LiveFailure.CodexSilent) : LiveResult.Ok(reading);
            }
            finally
            {
                try { process.StandardInput.Close(); } catch { /* already closed */ }
                try { if (!process.HasExited) process.Kill(entireProcessTree: true); } catch { /* gone */ }
            }
        }
    }
}
