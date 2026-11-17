using System.Text.RegularExpressions;

namespace Pasiphae.Pc;

/// <summary>A step that can't go ahead; the code tells the model why.</summary>
sealed class StepError(string code, string message) : Exception(message)
{
    public string Code { get; } = code;
}

/// <summary>
/// Your rules, enforced on this computer. Neither the relay nor the model can
/// bypass them: everything Pasiphae does here passes through this first.
///
///  - Paused: nothing runs.
///  - Off-limits programs: invisible and untouchable. A PC holds far more than a
///    phone (a terminal can do anything, a password manager holds everything),
///    so these are refused outright.
///  - Sends (send/post/delete/pay…): you approve each one on this computer,
///    unless the words being sent are words you just said to your own assistant.
/// </summary>
static partial class Safety
{
    /// <summary>
    /// Never, whoever asks: where your passwords live, Windows' own security
    /// prompts, and Pasiphae itself. No words and no button open these.
    /// </summary>
    static readonly HashSet<string> Never = new(StringComparer.OrdinalIgnoreCase)
    {
        "Pasiphae", "PasiphaeEngine",
        "1Password", "Bitwarden", "KeePass", "KeePassXC", "LastPass", "Dashlane", "NordPass", "ProtonPass", "Enpass", "RoboForm", "Authy Desktop",
        "consent", "CredentialUIBroker", "LockApp", "LogonUI",
    };

    /// <summary>
    /// Off-limits unless YOU open the door: powerful programs where one wrong
    /// step can do real damage. Pasiphae may use one only after you named it in
    /// your own request to your own assistant, or said yes to a question on this
    /// computer. The model can never grant this to itself.
    /// </summary>
    static readonly Dictionary<string, string[]> Guarded = new(StringComparer.OrdinalIgnoreCase)
    {
        // Only the tools that can quietly break Windows or switch its protection off.
        // Everything else (terminals, code editors, the Claude app, Settings, Task
        // Manager, the Start menu) is free to use, like any other program.
        ["regedit"] = ["registry", "regedit"],
        ["SecHealthUI"] = ["windows security", "defender", "antivirus"],
        ["gpedit"] = ["group policy"],
        ["UserAccountControlSettings"] = ["user account control"],
    };

    /// <summary>
    /// Places where a typed line is run as a command when Enter is pressed:
    /// terminals, and the Start menu's search box. Pasiphae may use them freely;
    /// the one thing it asks about is pressing Enter on a command you didn't dictate.
    /// </summary>
    static readonly HashSet<string> Terminals = new(StringComparer.OrdinalIgnoreCase)
    {
        "cmd", "powershell", "pwsh", "WindowsTerminal", "wt", "conhost", "OpenConsole", "bash", "wsl", "mintty", "alacritty", "wezterm-gui", "Hyper", "Tabby", "putty", "kitty",
        "SearchHost", "SearchApp", "StartMenuExperienceHost",
    };

    public static bool IsTerminal(string app) => Terminals.Contains(app);

    /// <summary>A terminal, or File Explorer's Run box / address bar: Enter runs what's typed.</summary>
    public static bool IsCommandLine(string app, string windowTitle, string? fieldName) =>
        IsTerminal(app) || (app.Equals("explorer", StringComparison.OrdinalIgnoreCase) && (windowTitle is "Run" || (fieldName ?? "").StartsWith("Address", StringComparison.OrdinalIgnoreCase)));

    /// <summary>Doors you've opened: program → when it closes again.</summary>
    static readonly Dictionary<string, long> Grants = new(StringComparer.OrdinalIgnoreCase);
    const long ShortGrantMs = 10 * 60_000, LongGrantMs = 60 * 60_000;

    static bool Granted(string app)
    {
        lock (Grants) return Grants.TryGetValue(app, out var until) && Environment.TickCount64 < until;
    }

    static void Grant(string app, long ms)
    {
        lock (Grants) Grants[app] = Environment.TickCount64 + ms;
    }

    /// <summary>Close every door you opened (the Pause button and the stop key do this).</summary>
    public static void RevokeAll()
    {
        lock (Grants) Grants.Clear();
    }

    /// <summary>Hidden from Pasiphae right now: a never-program, or a guarded one you haven't opened.</summary>
    public static bool IsBlocked(string app) => Never.Contains(app) || (Guarded.ContainsKey(app) && !Granted(app));

    /// <summary>The same rules in plain words, for the Pasiphae window to show.</summary>
    public static readonly string[] OffLimitsForPeople =
    [
        "Never: password managers and authenticators", "Never: password boxes in any app", "Never: Windows security prompts, and Pasiphae itself",
        "Only when you say so: Registry Editor, Windows Security, Group Policy",
        "Asks first: running a command you didn't dictate", "Asks first: sending, deleting, paying, discarding work",
    ];

    // Who is asking, for the batch that's running (one at a time).
    static Tray? _ui;
    static string? _said;

    /// <summary>Called as a batch starts: who to ask on this computer, and your own words (if they came from your own assistant).</summary>
    public static void Begin(Tray ui, string? said)
    {
        _ui = ui;
        _said = said;
    }

    static bool SaidNames(string[] words)
    {
        var said = $" {Spaces().Replace(NotWord().Replace((_said ?? "").ToLowerInvariant(), " "), " ").Trim()} ";
        return said.Length > 2 && words.Any(w => said.Contains($" {w} "));
    }

    /// <summary>
    /// Before touching a program. Free programs pass. Never-programs are refused.
    /// Guarded ones pass if you opened the door: by naming the program in your
    /// own request, or by saying yes here.
    /// </summary>
    public static void RequireVisible(string app) => Permit(app, app);

    /// <summary>The same check for something being opened by name ("Terminal") before its window exists.</summary>
    public static void PermitByName(string name)
    {
        var n = name.Trim().ToLowerInvariant();
        if (Never.Any(x => n.Contains(x.ToLowerInvariant())) || n.Contains("pasiphae"))
            throw new StepError("BLOCKED", $"Pasiphae never opens {name}. Ask the user to do this step.");
        var hit = Guarded.FirstOrDefault(g => g.Key.Equals(n, StringComparison.OrdinalIgnoreCase) || g.Value.Any(w => n.Contains(w) && w.Length > 3) || g.Value.Contains(n));
        if (hit.Key != null) Permit(hit.Key, name);
    }

    static void Permit(string app, string shown)
    {
        if (Never.Contains(app)) throw new StepError("BLOCKED", $"Pasiphae never uses {shown} on this computer, whoever asks. Ask the user to do this step themselves.");
        if (!Guarded.TryGetValue(app, out var words) || Granted(app)) return;
        // You named it yourself, to your own assistant: that's the order.
        if (SaidNames(words)) { GrantFamily(app, ShortGrantMs); Store.Audit("allow", shown, true, "you asked for it"); return; }
        int answer = _ui?.AskAccess(shown) ?? 0;
        if (answer == 0)
        {
            Store.Audit("allow", shown, false, "not allowed");
            throw new StepError("NEEDS_APPROVAL", $"{shown} is off-limits and the user didn't allow it on the computer (denied or no answer). Don't retry unless they ask.");
        }
        GrantFamily(app, answer == 2 ? LongGrantMs : ShortGrantMs);
        Store.Audit("allow", shown, true, answer == 2 ? "allowed for an hour" : "allowed for 10 minutes");
    }

    /// <summary>A terminal is several programs working together (the window, the shell inside it): open them as one.</summary>
    static void GrantFamily(string app, long ms)
    {
        Grant(app, ms);
        if (IsTerminal(app)) foreach (var t in Terminals) Grant(t, ms);
    }

    /// <summary>Does clicking this look irreversible? Unsure → treat as a send.</summary>
    public static bool LooksLikeSend(string? label) => !string.IsNullOrEmpty(label) && label.Length <= 60 && SendWords().IsMatch(label);

    [GeneratedRegex(@"\b(send|sent|post|publish|reply|comment|share|submit|delete|remove|erase|empty|format|pay|buy|purchase|order|checkout|transfer|withdraw|confirm|tweet|upload|forward|invite|accept|unsubscribe|block|report|uninstall|install|sign out|log out|discard|overwrite|replace all|don.?t save|close without saving|permanently|clear all|reset|wipe)\b", RegexOptions.IgnoreCase)]
    private static partial Regex SendWords();

    /// <summary>Places where typed text is run as a command instead of entered as text.</summary>
    public static void RequireTypable(string app, string windowTitle, string? fieldName)
    {
        // Nowhere is refused any more: the Run box and the address bar count as
        // command lines instead (see IsCommandLine), so Enter there asks first.
    }

    /// <summary>Key presses that open a command prompt or an admin menu.</summary>
    public static void RequireKeyAllowed(string combo)
    {
        // No key is refused. (Ctrl+Alt+Delete can't be sent by any program: Windows keeps it for itself.)
        _ = combo;
    }

    static readonly Queue<long> Sends = new();

    /// <summary>
    /// Call before an irreversible action. Waits for your answer on this computer.
    /// Returns how it was allowed, for the activity log.
    /// </summary>
    public static string AllowSend(Tray ui, string app, string what, string? text, string? said)
    {
        lock (Sends)
        {
            var now = Environment.TickCount64;
            while (Sends.Count > 0 && now - Sends.Peek() > 60_000) Sends.Dequeue();
            if (Sends.Count >= 15) throw new StepError("RATE_LIMITED", "Too many sends this minute on this computer. Wait.");
        }
        // You dictated these exact words to your own assistant: that's your OK.
        if (SaidIt(said, text)) return Record("you asked for it");
        var preview = string.IsNullOrWhiteSpace(text) ? "" : $"\n\n“{(text.Length > 400 ? text[..400] + "…" : text)}”";
        if (!ui.Ask($"Let Pasiphae {what} in {app}?", $"Pasiphae wants to {what}.{preview}"))
            throw new StepError("NEEDS_APPROVAL", $"The user didn't approve \"{what}\" in {app} on the computer (denied or no answer). Don't retry unless they ask.");
        return Record("approved on this computer");
    }

    static string Record(string how)
    {
        lock (Sends) Sends.Enqueue(Environment.TickCount64);
        return how;
    }

    /// <summary>The text being sent appears in what you yourself asked for.</summary>
    static bool SaidIt(string? said, string? text)
    {
        static string Loose(string? s) => Spaces().Replace(NotWord().Replace((s ?? "").ToLowerInvariant(), " "), " ").Trim();
        var t = Loose(text);
        return t.Length > 0 && $" {Loose(said)} ".Contains($" {t} ");
    }

    [GeneratedRegex(@"[^\p{L}\p{N}\s]")] private static partial Regex NotWord();
    [GeneratedRegex(@"\s+")] private static partial Regex Spaces();
}
