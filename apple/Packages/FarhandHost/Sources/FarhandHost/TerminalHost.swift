import Darwin
import FarhandCore
import Foundation

/// HostTerminalProvider for the Mac: the user's login shell, in their home folder,
/// on a fresh PTY (README §6, Terminal). The app isn't sandboxed, so the shell runs
/// with the user's normal rights, exactly like a Terminal window.
public final class TerminalHost: HostTerminalProvider, @unchecked Sendable {
    /// The "Allow terminal access" setting, read at every TerminalOpen.
    public var isAllowed: () -> Bool

    public init(isAllowed: @escaping () -> Bool = { true }) {
        self.isAllowed = isAllowed
    }

    public func terminalBlockedReason() -> String? {
        isAllowed() ? nil : TerminalDefaults.disabledReason
    }

    public func openTerminal(cols: Int, rows: Int, term: String, events: HostTerminalEvents) throws -> HostTerminal {
        let account = Self.account()
        return try PTYProcess(executable: account.shell, arguments: [Self.loginArgv0(account.shell)],
                              environment: Self.environment(term: term, account: account),
                              directory: account.home, cols: cols, rows: rows, events: events)
    }

    public struct Account: Equatable {
        public var user: String
        public var home: String
        public var shell: String
    }

    /// The current user's name, home and login shell (from the user database, not the
    /// app's environment), falling back to /bin/zsh when the shell isn't usable.
    public static func account() -> Account {
        var user = NSUserName()
        var home = NSHomeDirectory()
        var shell = ""
        if let pw = getpwuid(getuid()) {
            user = String(cString: pw.pointee.pw_name)
            home = String(cString: pw.pointee.pw_dir)
            shell = String(cString: pw.pointee.pw_shell)
        }
        return Account(user: user, home: home, shell: usableShell(shell))
    }

    static func usableShell(_ shell: String) -> String {
        shell.hasPrefix("/") && access(shell, X_OK) == 0 ? shell : "/bin/zsh"
    }

    /// argv[0] for a login shell: "-" + the shell's name, e.g. "-zsh".
    public static func loginArgv0(_ shell: String) -> String {
        "-" + (shell as NSString).lastPathComponent
    }

    /// A clean environment, like a new Terminal window gets: none of the app's own
    /// variables leak into the shell. The login shell builds PATH from /etc/paths
    /// (path_helper in /etc/zprofile) and the user's own startup files.
    public static func environment(term: String, account: Account, inherited: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        let locale = utf8Locale()
        var env: [String: String] = [
            "HOME": account.home,
            "USER": account.user,
            "LOGNAME": account.user,
            "SHELL": account.shell,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "TERM": ChannelValidator.termName(term),
            "COLORTERM": "truecolor",
            "LANG": locale,
            "LC_CTYPE": locale,
            "TERM_PROGRAM": "Farhand",
        ]
        // Per-user temp folder and the ssh-agent socket launchd gives GUI apps.
        for key in ["TMPDIR", "SSH_AUTH_SOCK"] { if let v = inherited[key], !v.isEmpty { env[key] = v } }
        return env.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
    }

    /// e.g. "fr_FR.UTF-8" from the user's region settings, if the system has that locale
    /// (a mixed setting like English in Germany has no "en_DE"); otherwise "en_US.UTF-8".
    static func utf8Locale(_ locale: Locale = .current) -> String {
        let fallback = "en_US.UTF-8"
        guard let lang = locale.language.languageCode?.identifier, let region = locale.region?.identifier,
              lang.allSatisfy(\.isLetter), region.allSatisfy(\.isLetter) else { return fallback }
        let name = "\(lang)_\(region).UTF-8"
        return FileManager.default.fileExists(atPath: "/usr/share/locale/\(name)") ? name : fallback
    }
}
