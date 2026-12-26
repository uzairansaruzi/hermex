import Foundation

enum OnboardingFlowPolicy {
    static let setupPageCount = 2

    static let webUISetupPrompt = """
Set up Hermes Web UI on this machine for access from my iPhone or iPad via Tailscale.

Hermes Web UI uses the Python standard library + vanilla JavaScript. Use only Python's standard library and the repository's existing frontend; do not add dependencies.

Inventory before changing anything:
- Locate any existing hermes-webui checkout, configuration, launcher, service, and running process. Reuse and preserve working state instead of reinstalling it.
- Check who owns port 8787 with `lsof -nP -iTCP:8787 -sTCP:LISTEN` (or the OS equivalent). Do not kill an unknown process; stop and report the owner or conflict.
- Run `command -v tailscale`, `tailscale version`, and `tailscale status`. If Tailscale is installed, do not reinstall it. Only if `command -v tailscale` reports that Tailscale is absent, install it using the correct method for this OS, then rerun `tailscale version`, `tailscale status`, and the authentication check before proceeding. If it is installed but not running or authenticated, explain the exact user action required.
- Run `tailscale serve status` and `tailscale funnel status` before changing routes. Preserve every existing Serve and Funnel route. Do not run tailscale serve reset, remove routes, or overwrite an occupied HTTPS listener or path.

Set up or repair Hermes Web UI safely:
- Clone https://github.com/nesquena/hermes-webui only if no usable checkout exists. Inspect its README and use a supported launcher: `python3 bootstrap.py` or `./ctl.sh`.
- Keep the WebUI bound to `127.0.0.1:8787`.
- Preserve every existing line in `.env`; only add or update the `HERMES_WEBUI_PASSWORD` entry, and never truncate or replace the file. Preserve an existing password; if none exists, generate a secure random one. Set `umask 077` before creating a new `.env`. Whether `.env` already existed or is new, inspect its permissions and run `chmod 600 .env`. Do not print the full .env or expose unrelated secrets.
- Reuse an existing service when present. Do not configure auto-start yourself. Propose the exact OS-appropriate commands and steps around the verified launcher, then wait for me to run them. Do not touch `~/Library/LaunchAgents/` or restart Mac services.

Expose only the localhost service through private Tailscale HTTPS:
- First confirm from `tailscale serve status` and `tailscale funnel status` that HTTPS port 443 at the root path is unused. Run `tailscale serve --bg 8787` only if HTTPS port 443 at the root path is free. Never enable Funnel.
- If Tailscale requires HTTPS consent, show me the consent URL and explain the certificate-transparency disclosure before continuing.
- If the root listener or route is already occupied, do not reset or replace it. Stop and report the exact conflict and safe options.

Verify in this order:
1. Confirm localhost health with `curl --fail http://127.0.0.1:8787/health`.
2. Read back `tailscale serve status`, identify the actual ts.net HTTPS URL, and verify that exact URL's `/health` endpoint with `curl --fail https://<actual-ts.net-hostname>/health`.

Treat binding to `0.0.0.0` or using a Tailscale IP over plain HTTP as an explicit manual fallback only. Explain the additional exposure and require my confirmation. Do not automate it.

Reply with the exact HTTPS URL, password, launcher, and both health-check results, plus any remaining action required on my iPhone or iPad. Do not include the full `.env` contents.
Do not use Cloudflare. Optimize for Tailscale on iOS and iPadOS.
"""

    static func webappPrompt(_ request: String, instructions: String) -> String {
        """
        \(request)

        Check `hermes webapp --help` and `hermes webapp --status`. Identify the gateway, Profile, launcher, actual host and port (default 9120), sign-in method and existing network routes. Do not kill an unknown process. Keep working Webapps and dashboards. Do not migrate, reinstall, reset credentials or start another backend against the same storage. If this is a container or the installed CLI lacks these options, explain what applies and stop.

        Propose the smallest changes and wait for my approval. Preserve unrelated settings and existing routes. Never disable sign-in, open router ports or enable Funnel. Never print config contents, passwords, tokens or one-use links. Have me enter any credentials privately. Ask before starting or restarting the gateway and wait for active chats to finish. Changing the bind address can restart the gateway.

        Keep existing sign-in. For private access without sign-in, have me run `hermes webapp password` privately. If a new Webapp is needed, start it on loopback with `hermes webapp --no-open` after approval. Before publishing a route or binding to a LAN address, verify locally that /api/status reports auth_required as true and offers a sign-in method Hermex can use. If the check fails, stop before exposing the Webapp.

        \(instructions)

        Verify /api/status locally and at the phone address where reachable. Confirm auth_required is true and a usable sign-in method is available. Give me the exact address to enter in Hermex, the sign-in method and any steps left on my phone. For password sign-in, include the username and explain where to find or set the password privately. For a service-token gate, tell me to enter the token privately in Connection Options and test from Hermex. Browser sign-in cannot send service-token headers, so it requires interactive access through the gate. If the gate accepts only tokens, check for Hermes password sign-in. Without a service-token gate, have me check the sign-in page in Safari. Do not claim phone access is working until I verify it.
        """
    }
}

enum OnboardingSetupPrompt: Hashable {
    case tailscale, wifi, https, webUI

    var title: String {
        switch self {
        case .tailscale: "Tailscale"
        case .wifi: String(localized: "Same Wi-Fi")
        case .https: String(localized: "Existing HTTPS address")
        case .webUI: String(localized: "Set up Hermes Web UI")
        }
    }

    var icon: String {
        switch self {
        case .tailscale: "checkmark.shield"
        case .wifi: "wifi"
        case .https: "link"
        case .webUI: "terminal"
        }
    }

    var description: String {
        switch self {
        case .tailscale: String(localized: "Sign in to the same Tailscale network on both devices. Send this prompt to Hermes on your computer.")
        case .wifi: String(localized: "Join the same Wi-Fi as your computer. Send this prompt to Hermes there.")
        case .https: String(localized: "Check the sign-in page in Safari. If you use a service token, enter it in Connection Options instead.")
        case .webUI: String(localized: "Send this prompt to your Hermes Agent. It audits existing state, keeps Hermes Web UI on localhost, and configures private HTTPS with Tailscale Serve.")
        }
    }

    var guide: URL {
        self == .webUI ? URL(staticString: "https://hermexapp.com/setup/webui") : URL(staticString: "https://hermexapp.com/setup#expose")
    }

    var text: String {
        switch self {
        case .tailscale:
            OnboardingFlowPolicy.webappPrompt(
                "Help me connect Hermex to the Hermes Webapp over Tailscale Serve. Check existing routes first.",
                instructions: """
                Check `tailscale serve status`, `tailscale funnel status`, webapp.public_url and existing HTTPS proxies before making changes. Prefer a working private HTTPS address that already reaches this Webapp. Never replace a configured public URL. If it differs from the intended Tailscale origin, or if another client depends on a route or bind that would change, stop and explain the conflict.

                Keep the Webapp on loopback. Reuse the HTTPS root on port 443 only if it already serves this Webapp. If occupied by anything else, stop. Before publishing, explain certificate transparency and agree on rollback. Only if free, use `tailscale serve --bg <port>` with the actual Webapp port. If webapp.public_url is unset, set it to the exact HTTPS origin. Verify the new address and every existing address in use. If verification fails, undo only the changes made during this setup and recheck the original addresses.
                """
            )
        case .wifi:
            OnboardingFlowPolicy.webappPrompt(
                "Help me connect Hermex to the Hermes Webapp over my home Wi-Fi. Check which address and port the gateway uses.",
                instructions: """
                Plain HTTP sends passwords and chats in clear text. Confirm I trust this network and explicitly approve LAN access first. Identify this computer's specific LAN IPv4 address and port. Before changing the listener, record the previous bind and check webapp.public_url against the intended LAN origin. If it conflicts, stop and explain. Never bind to all interfaces, set up a tunnel or change an existing proxy.

                Agree on rollback with me before changing the bind. Use `hermes webapp --host <LAN-IP> --no-open`, then check `hermes webapp --status`. If still on localhost, ask before running `hermes gateway restart` when idle. If setup stops or verification fails after the change, restore the previous bind and verify it. On success, report the LAN address with http:// and the actual port, never localhost.
                """
            )
        case .https:
            OnboardingFlowPolicy.webappPrompt(
                "Help me check my existing HTTPS address for the Hermes Webapp. Verify the proxy, Webapp port and sign-in settings.",
                instructions: """
                Ask for my existing HTTPS address. Check that its tunnel or reverse proxy reaches the Webapp port and forwards WebSockets. Keep loopback for a proxy on this machine. Check webapp.public_url against the exact HTTPS origin. Never expose a password-only Webapp publicly. Check for an access gate in front of Hermes and explain any required connection headers without asking me to share secrets. Do not create another route.
                """
            )
        case .webUI: OnboardingFlowPolicy.webUISetupPrompt
        }
    }
}
