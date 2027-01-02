# Changelog

Notable changes to Hermex. Version headings correspond to App Store releases;
unreleased changes accumulate at the top. Format follows
[Keep a Changelog](https://keepachangelog.com/) with Added / Changed / Fixed /
Security sections per release.

## [Unreleased]

## [2.8.0]

Your agents can use your iPhone or iPad, if you allow it. Device Access shares
your calendars, reminders, contacts, location and Health with the Profiles you
choose, and lets an agent set alarms and timers. Everything is off until you
turn it on. You can also browse ready-made agents and add one as a Bot, and
long chats open faster and scroll more smoothly. ([#2016], [#2199], [#2039],
[#2054], [#2052])

### Added
- Share calendars, reminders, contacts and location with a Profile in Settings
  → your server → Device Access. Reading and making changes have separate
  switches. What an agent reads goes to your Hermes host and its AI provider.
  Needs the Hermes Mobile plugin on the host, and requests are answered only
  while Hermex is open. ([#2021], [#2022])
- Let an agent read the Health categories you choose, and log entries such as
  water, meals and weight. ([#2024])
- Let an agent set alarms and timers on iOS 26 or later. See and delete them
  in Alarms and Timers. ([#2023])
- Browse Agents shows what a ready-made agent does and what it can access,
  then adds it as a Bot with suggested first prompts. Needs Hermes 1.1.3 or
  later. ([#2199], [#2203])
- Sign in to model providers, save their API keys and add your own model
  server in Settings → your server → Providers. ([#2027], [#2029])
- Choose a Profile's fallback models and the model for delegated work in
  Default Model. ([#2177])
- MCP Servers shows which servers are connected, failing or waiting for
  sign-in. Test one, or sign in to it from your phone. ([#2129], [#2142])
- Messaging Access lists who is waiting to message your agent on platforms
  such as Telegram and Discord. Approve or revoke them there. ([#2130])
- Approvals show file changes, who will receive a message, and whether a
  command runs on your Hermes host, in Docker or on another machine, when your
  host reports them. ([#2154])
- Choose which scheduled Tasks to allow when Hermes proposes several at once.
  ([#2151])
- See how long you have left to answer a question or approval, when your host
  sends a deadline. ([#2181])
- Answer a question after it timed out, or ask for an expired approval again
  on hosts that report the timeout. ([#2178])
- Needs You describes the approval that is waiting, or counts them. ([#2183])
- A Bot's chat shows teammates that need you or failed, on hosts that report
  them. Tap one that needs you to open its chat. ([#2157])
- Review each delegated worker's branch, changes and pull request from
  Delegated work, on hosts that list them. ([#2156])
- Start a new chat from a single reply. The reply is quoted in the draft.
  ([#2188])
- Type `@` to mention a past session, or your Git changes with `@diff` and
  `@staged` on hosts that support them. Session links in replies open the
  session. ([#2186], [#2187])
- Mention a file from This Chat in your draft. ([#2189])
- Retry a failed dictation in a Hermes chat without recording again.
  ([#2185])
- Server first dictation shows the words as you speak, on hosts that support
  it. ([#2153], [#2158])
- Select several sessions to archive or restore, or several Tasks to pause or
  resume, with Undo. ([#2191])
- Filter Scheduled sessions by Delivered or Unread. Read status matches Hermes
  Desktop. ([#2152])
- Tasks tell a failed run from a failed delivery. Fix in Chat drafts a message
  about the failure. ([#2190])
- Paste text into Bot Screen from the keyboard row. Thanks
  [@moveingsun](https://github.com/moveingsun). ([#2123])

### Changed
- Long chats and the session list show their newest items first and load the
  rest right after. ([#2039], [#2054], [#2038])
- Scrolling, streaming, long code and Listen are smoother, and pictures in
  replies use less memory. ([#2052], [#2042], [#2051], [#2045], [#2046],
  [#2053])
- Hermex downloads less when a reply finishes, while chats work and when you
  return to the app. While chats work, previews and order in the session list
  can be up to 10 seconds behind. ([#2049], [#2050], [#2036])
- Setup asks how your phone will reach Hermes, then gives matching steps for
  Tailscale, trusted Wi-Fi or HTTPS. ([#2103])
- Code in dark mode uses the VS Code dark colors, and keywords are no longer
  white. ([#2096], [#2098])
- Response Complete Alerts appears only when you have a Web UI server, because
  it never worked with Hermes servers. ([#2112])

### Fixed
- Thinking offers only the levels the model supports, when your host lists
  them. ([#2208])
- Very long paragraphs, logs and code in a reply no longer show up blank.
  ([#2125])
- Dictate a follow-up while a reply is running. ([#2120])
- On iPad and an unfolded iPhone Duo, the sidebar stays as you left it when
  you return to the app. ([#2124])
- Tapping where the message box is about to appear no longer switches between
  Bots and Sessions. ([#2173])
- Sessions and Bots waiting for you show under the right Profile. ([#2180])
- With Show Previews on, a notification clears once you read the reply or
  settle the request. ([#2182])
- Send Test Notification now registers your iPhone with the relay again first,
  and shows an error if that fails instead of saying it was sent. ([#2211])
- Your submitted answers stay in the chat when another question in the same
  batch times out or is skipped. ([#2176])
- Plain-language approval summaries no longer assume a command runs in the
  chat's folder. ([#2206])
- A sent message no longer briefly appears twice, text before a tool stays
  above it, and tables no longer flash as raw text while streaming. ([#2136],
  [#2139], [#2140])
- The composer's controls no longer overlap as the keyboard moves, and the
  jump to latest button stays in place when a reply finishes. ([#2137],
  [#2138])
- Folded turns no longer leave blank space above the reply. ([#2111])
- Show in Chat works again for files written by a tool. ([#2054])
- Formulas with an equation number are drawn, and short formulas are no longer
  cut off. ([#2127])
- Tool output appears exactly as the tool printed it. ([#2063])
- Thinking previews keep stars in file patterns and math, and one tool no
  longer shows as two rows. ([#2072])
- Response Speed works in Hermes chats. ([#2018])
- Paste PDFs, ZIPs and other documents copied in the Files app. ([#2126])
- HEIC and TIFF photos and TypeScript files open in Files. ([#2070],
  [#2108])
- Undo after archiving a Card works while the Board reloads, and offers Try
  Again if it fails. ([#2076], [#2101])
- Tapping a bot notification closes Add Server instead of opening the chat
  behind it. ([#2064])
- Settings shows the Hermes version the server runs now. ([#2121])
- A failed plugin removal says so. ([#2071])
- Removing a server also clears its leftover settings, drafts, cached chats
  and Live Activity. ([#2128], [#2069])
- Previews, exports, and dictation or voice note recordings left behind when
  the app closes are deleted at the next launch. The offline cache stops
  growing. ([#2044], [#2210], [#2043])
- Web UI replies keep reconnecting after a longer outage and no longer lose
  letters, and an open Board recovers after a server restart. ([#2119],
  [#2061], [#2073])
- An expired Web UI session shows sign-in right away. ([#2067])
- Response Complete Alerts can be turned on after restoring a backup to a new
  iPhone. ([#2062])
- Fixed crashes when a message's menu outlived the message, when a Kanban or
  Bot Screen connection dropped, and when Swift code held a very long word.
  ([#2174], [#2175], [#2057])
- Git terms are translated correctly, and several texts that stayed English
  are now translated. ([#2107], [#2079])
- An opt-in weekly usage report that fails to send is tried again the next
  time you open the app. ([#2017])

### Security
- Offline chats are no longer included in device backups, because they can
  repeat Health data. After restoring a device, they load from the server
  again. ([#2028])
- Every live connection to a Hermes host now refuses redirects. ([#2113])

[#2016]: https://github.com/uzairansaruzi/hermex/issues/2016
[#2017]: https://github.com/uzairansaruzi/hermex/pull/2017
[#2018]: https://github.com/uzairansaruzi/hermex/pull/2018
[#2021]: https://github.com/uzairansaruzi/hermex/pull/2021
[#2022]: https://github.com/uzairansaruzi/hermex/pull/2022
[#2023]: https://github.com/uzairansaruzi/hermex/pull/2023
[#2024]: https://github.com/uzairansaruzi/hermex/pull/2024
[#2027]: https://github.com/uzairansaruzi/hermex/pull/2027
[#2028]: https://github.com/uzairansaruzi/hermex/pull/2028
[#2029]: https://github.com/uzairansaruzi/hermex/pull/2029
[#2036]: https://github.com/uzairansaruzi/hermex/pull/2036
[#2038]: https://github.com/uzairansaruzi/hermex/pull/2038
[#2039]: https://github.com/uzairansaruzi/hermex/pull/2039
[#2042]: https://github.com/uzairansaruzi/hermex/pull/2042
[#2043]: https://github.com/uzairansaruzi/hermex/pull/2043
[#2044]: https://github.com/uzairansaruzi/hermex/pull/2044
[#2045]: https://github.com/uzairansaruzi/hermex/pull/2045
[#2046]: https://github.com/uzairansaruzi/hermex/pull/2046
[#2049]: https://github.com/uzairansaruzi/hermex/pull/2049
[#2050]: https://github.com/uzairansaruzi/hermex/pull/2050
[#2051]: https://github.com/uzairansaruzi/hermex/pull/2051
[#2052]: https://github.com/uzairansaruzi/hermex/pull/2052
[#2053]: https://github.com/uzairansaruzi/hermex/pull/2053
[#2054]: https://github.com/uzairansaruzi/hermex/pull/2054
[#2057]: https://github.com/uzairansaruzi/hermex/pull/2057
[#2061]: https://github.com/uzairansaruzi/hermex/pull/2061
[#2062]: https://github.com/uzairansaruzi/hermex/pull/2062
[#2063]: https://github.com/uzairansaruzi/hermex/pull/2063
[#2064]: https://github.com/uzairansaruzi/hermex/pull/2064
[#2067]: https://github.com/uzairansaruzi/hermex/pull/2067
[#2069]: https://github.com/uzairansaruzi/hermex/pull/2069
[#2070]: https://github.com/uzairansaruzi/hermex/pull/2070
[#2071]: https://github.com/uzairansaruzi/hermex/pull/2071
[#2072]: https://github.com/uzairansaruzi/hermex/pull/2072
[#2073]: https://github.com/uzairansaruzi/hermex/pull/2073
[#2076]: https://github.com/uzairansaruzi/hermex/pull/2076
[#2079]: https://github.com/uzairansaruzi/hermex/pull/2079
[#2096]: https://github.com/uzairansaruzi/hermex/pull/2096
[#2098]: https://github.com/uzairansaruzi/hermex/pull/2098
[#2101]: https://github.com/uzairansaruzi/hermex/pull/2101
[#2103]: https://github.com/uzairansaruzi/hermex/pull/2103
[#2107]: https://github.com/uzairansaruzi/hermex/pull/2107
[#2108]: https://github.com/uzairansaruzi/hermex/pull/2108
[#2111]: https://github.com/uzairansaruzi/hermex/pull/2111
[#2112]: https://github.com/uzairansaruzi/hermex/pull/2112
[#2113]: https://github.com/uzairansaruzi/hermex/pull/2113
[#2119]: https://github.com/uzairansaruzi/hermex/pull/2119
[#2120]: https://github.com/uzairansaruzi/hermex/pull/2120
[#2121]: https://github.com/uzairansaruzi/hermex/pull/2121
[#2123]: https://github.com/uzairansaruzi/hermex/pull/2123
[#2124]: https://github.com/uzairansaruzi/hermex/pull/2124
[#2125]: https://github.com/uzairansaruzi/hermex/pull/2125
[#2126]: https://github.com/uzairansaruzi/hermex/pull/2126
[#2127]: https://github.com/uzairansaruzi/hermex/pull/2127
[#2128]: https://github.com/uzairansaruzi/hermex/pull/2128
[#2129]: https://github.com/uzairansaruzi/hermex/pull/2129
[#2130]: https://github.com/uzairansaruzi/hermex/pull/2130
[#2136]: https://github.com/uzairansaruzi/hermex/pull/2136
[#2137]: https://github.com/uzairansaruzi/hermex/pull/2137
[#2138]: https://github.com/uzairansaruzi/hermex/pull/2138
[#2139]: https://github.com/uzairansaruzi/hermex/pull/2139
[#2140]: https://github.com/uzairansaruzi/hermex/pull/2140
[#2142]: https://github.com/uzairansaruzi/hermex/pull/2142
[#2151]: https://github.com/uzairansaruzi/hermex/pull/2151
[#2152]: https://github.com/uzairansaruzi/hermex/pull/2152
[#2153]: https://github.com/uzairansaruzi/hermex/pull/2153
[#2154]: https://github.com/uzairansaruzi/hermex/pull/2154
[#2156]: https://github.com/uzairansaruzi/hermex/pull/2156
[#2157]: https://github.com/uzairansaruzi/hermex/pull/2157
[#2158]: https://github.com/uzairansaruzi/hermex/pull/2158
[#2173]: https://github.com/uzairansaruzi/hermex/pull/2173
[#2174]: https://github.com/uzairansaruzi/hermex/pull/2174
[#2175]: https://github.com/uzairansaruzi/hermex/pull/2175
[#2176]: https://github.com/uzairansaruzi/hermex/pull/2176
[#2177]: https://github.com/uzairansaruzi/hermex/pull/2177
[#2178]: https://github.com/uzairansaruzi/hermex/pull/2178
[#2180]: https://github.com/uzairansaruzi/hermex/pull/2180
[#2181]: https://github.com/uzairansaruzi/hermex/pull/2181
[#2182]: https://github.com/uzairansaruzi/hermex/pull/2182
[#2183]: https://github.com/uzairansaruzi/hermex/pull/2183
[#2185]: https://github.com/uzairansaruzi/hermex/pull/2185
[#2186]: https://github.com/uzairansaruzi/hermex/pull/2186
[#2187]: https://github.com/uzairansaruzi/hermex/pull/2187
[#2188]: https://github.com/uzairansaruzi/hermex/pull/2188
[#2189]: https://github.com/uzairansaruzi/hermex/pull/2189
[#2190]: https://github.com/uzairansaruzi/hermex/pull/2190
[#2191]: https://github.com/uzairansaruzi/hermex/pull/2191
[#2199]: https://github.com/uzairansaruzi/hermex/pull/2199
[#2203]: https://github.com/uzairansaruzi/hermex/pull/2203
[#2206]: https://github.com/uzairansaruzi/hermex/pull/2206
[#2208]: https://github.com/uzairansaruzi/hermex/pull/2208
[#2210]: https://github.com/uzairansaruzi/hermex/pull/2210
[#2211]: https://github.com/uzairansaruzi/hermex/pull/2211

## [2.7.1] - 2026-12-29

### Fixed
- Bots whose chat had moved to a new session open again on newer Hermes hosts,
  instead of showing "The conversation identity changed." ([#2115])

[#2115]: https://github.com/uzairansaruzi/hermex/pull/2115

## [2.7.0] - 2026-12-27

Hermex has a refreshed look, from first launch through chat, Bots, Tasks,
Kanban and Settings. Find a message in the chat you're in, jump back to an
earlier prompt, and see the files and images a chat produced in one place.
Folding an iPhone Duo or resizing an iPad window now keeps your place.
([#1338], [#1968], [#1955], [#1988])

### Added
- Find in Chat highlights matches and lists them by day and speaker. Search
  results from Sessions and Bots open at the matching message. ([#1953],
  [#1968])
- Jump to an earlier prompt in a long Hermes chat, then go back to the latest
  reply. ([#1952])
- Find messages in a group room, filtered by who sent them. ([#1995])
- See a Hermes chat's images and files under This Chat in Files, then save,
  share or show one in the chat. ([#1955])
- Mention a workspace file in your draft from its preview or the file browser,
  in Hermes chats with a local workspace. ([#1984])
- Check a background command's output and stop it from Processes, on Hermes
  hosts that support it. ([#1951])
- Goal Details shows why a goal is waiting and what counts as done. ([#1949])
- Turn on Read replies aloud in Settings → Composer to hear Hermes replies as
  they stream. ([#1956])
- Switch between favorite and recent models from the composer. ([#1963])
- Search commands, skills and workspace files without changing your draft.
  ([#1965])
- Search Settings, and find Archived Sessions by name. ([#1976], [#1986])
- Filter sessions to pinned chats, and spot unsent text by its Draft badge.
  ([#1987], [#1991])
- Set the Bots inbox to Manual and arrange chats in your own order. ([#2007])
- Bot notifications show the bot's avatar. ([#2012])
- Pick the Hermex theme in Settings → Appearance. ([#1994])

### Changed
- Sessions shows its utilities as compact icons, so more chats fit on screen.
  Settings → Appearance → Utility Layout brings back rows. ([#1961])
- Finished tool activity folds above the reply. Open a failed command without
  expanding the whole turn. ([#1967])
- Schedule a Hermes Task by day and time instead of writing a cron expression,
  and see Tasks grouped by when they run next. ([#1978])
- When a Card or Memory changes on the host while you edit, compare both
  versions instead of losing one. ([#1979])
- Unfinished answers to a question survive a reconnect or leaving the chat,
  and Skip all this session asks before turning approvals off. ([#1983])
- Swipe a room message to reply. Pinned bots are larger. ([#1974])
- Browse folders when you choose a workspace for a new Hermes chat. ([#1992])
- See which attachment is uploading and which one failed. A Hermes message can
  now carry 100 MB, and skipped files are listed with the reason. ([#1954],
  [#2000])
- Server first dictation is transcribed while you talk when your Hermes host
  supports live transcription. ([#2010])
- Tap the offline banner to reconnect. ([#1986], [#1995])
- When microphone or speech access is off, dictation offers a shortcut to iOS
  Settings. ([#1985])
- The reply notification offer appears inside the chat instead of as an alert.
  ([#1989])

### Fixed
- Photos accepts taps in the composer on iOS 18. ([#2009])
- The Bots and Sessions switch stays visible on narrow iPhones. ([#2008])
- Opening a chat on an unfolded iPhone Duo no longer crashes. ([#1957])
- Picking another icon after saving a bot no longer crashes. Thanks
  [@ricoloic](https://github.com/ricoloic). ([#1959])
- Your reading position holds steady while replies arrive, and you can scroll
  long Thinking text while it streams. ([#1946], [#1945])
- A failed Hermes turn shows its reason. Thanks
  [@AvocadoSV](https://github.com/AvocadoSV). ([#1970])
- Web UI wakeups no longer look like messages you typed. Thanks
  [@kurinzo](https://github.com/kurinzo). ([#1998])
- Sending and finishing a reply no longer stall while a Live Activity updates.
  ([#1947])
- The Git menu shows the current branch and changes when you open it.
  ([#1950])
- After a push plugin update, Restart Hermes appears only on hosts that can
  restart themselves. ([#2002])
- The Limits widget keeps its last reading when a refresh fails. ([#2005])
- A canceled or failed attachment no longer removes files from other drafts.
  ([#2004])
- Canceling Share To discards the share instead of bringing it back at the
  next launch. ([#1986])

### Security
- Signing in to a Web UI server again no longer sends its saved headers or
  password to a different address. ([#1999])

[#1338]: https://github.com/uzairansaruzi/hermex/issues/1338
[#1945]: https://github.com/uzairansaruzi/hermex/pull/1945
[#1946]: https://github.com/uzairansaruzi/hermex/pull/1946
[#1947]: https://github.com/uzairansaruzi/hermex/pull/1947
[#1949]: https://github.com/uzairansaruzi/hermex/pull/1949
[#1950]: https://github.com/uzairansaruzi/hermex/pull/1950
[#1951]: https://github.com/uzairansaruzi/hermex/pull/1951
[#1952]: https://github.com/uzairansaruzi/hermex/pull/1952
[#1953]: https://github.com/uzairansaruzi/hermex/pull/1953
[#1954]: https://github.com/uzairansaruzi/hermex/pull/1954
[#1955]: https://github.com/uzairansaruzi/hermex/pull/1955
[#1956]: https://github.com/uzairansaruzi/hermex/pull/1956
[#1957]: https://github.com/uzairansaruzi/hermex/pull/1957
[#1959]: https://github.com/uzairansaruzi/hermex/pull/1959
[#1961]: https://github.com/uzairansaruzi/hermex/pull/1961
[#1963]: https://github.com/uzairansaruzi/hermex/pull/1963
[#1965]: https://github.com/uzairansaruzi/hermex/pull/1965
[#1967]: https://github.com/uzairansaruzi/hermex/pull/1967
[#1968]: https://github.com/uzairansaruzi/hermex/pull/1968
[#1970]: https://github.com/uzairansaruzi/hermex/pull/1970
[#1974]: https://github.com/uzairansaruzi/hermex/pull/1974
[#1976]: https://github.com/uzairansaruzi/hermex/pull/1976
[#1978]: https://github.com/uzairansaruzi/hermex/pull/1978
[#1979]: https://github.com/uzairansaruzi/hermex/pull/1979
[#1983]: https://github.com/uzairansaruzi/hermex/pull/1983
[#1984]: https://github.com/uzairansaruzi/hermex/pull/1984
[#1985]: https://github.com/uzairansaruzi/hermex/pull/1985
[#1986]: https://github.com/uzairansaruzi/hermex/pull/1986
[#1987]: https://github.com/uzairansaruzi/hermex/pull/1987
[#1988]: https://github.com/uzairansaruzi/hermex/pull/1988
[#1989]: https://github.com/uzairansaruzi/hermex/pull/1989
[#1991]: https://github.com/uzairansaruzi/hermex/pull/1991
[#1992]: https://github.com/uzairansaruzi/hermex/pull/1992
[#1994]: https://github.com/uzairansaruzi/hermex/pull/1994
[#1995]: https://github.com/uzairansaruzi/hermex/pull/1995
[#1998]: https://github.com/uzairansaruzi/hermex/pull/1998
[#1999]: https://github.com/uzairansaruzi/hermex/pull/1999
[#2000]: https://github.com/uzairansaruzi/hermex/pull/2000
[#2002]: https://github.com/uzairansaruzi/hermex/pull/2002
[#2004]: https://github.com/uzairansaruzi/hermex/pull/2004
[#2005]: https://github.com/uzairansaruzi/hermex/pull/2005
[#2007]: https://github.com/uzairansaruzi/hermex/pull/2007
[#2008]: https://github.com/uzairansaruzi/hermex/pull/2008
[#2009]: https://github.com/uzairansaruzi/hermex/pull/2009
[#2010]: https://github.com/uzairansaruzi/hermex/pull/2010
[#2012]: https://github.com/uzairansaruzi/hermex/pull/2012

## [2.6.0] - 2026-12-22

You can change a queued prompt without stopping the current reply. On a
supported Hermes Webapp, edit the prompt, delete it, or use Steer Now to
send it into the current turn. ([#1935])

### Added
- Edit or delete one queued prompt, or choose Steer Now while Hermes is
  working. Saving an edit moves that prompt to the end of the queue. ([#1935])
- Tap the context ring to see which categories and files use the most tokens
  and which files Hermes skipped. ([#1933])
- Expand a tool call to see the image it examined or created. Tap the image
  to open it full screen. ([#1934])
- Choose a model and Thinking level for one Kanban Card without changing the
  other Cards that use the same Profile. ([#1932])
- Use the VoiceOver Headings rotor to jump between prompts and replies.
  VoiceOver reads new Hermes replies aloud when they finish while the chat
  is open. ([#1936])

### Fixed
- Large Hermes videos now stream in chat, and you can export the original
  even over a slow connection. ([#1942])
- Approval requests no longer cover queued prompts while you type. ([#1941])
- Chats on other Profiles reconnect after a Hermes restart changes how the
  host routes sessions. ([#1931])

[#1935]: https://github.com/uzairansaruzi/hermex/pull/1935
[#1933]: https://github.com/uzairansaruzi/hermex/pull/1933
[#1934]: https://github.com/uzairansaruzi/hermex/pull/1934
[#1932]: https://github.com/uzairansaruzi/hermex/pull/1932
[#1936]: https://github.com/uzairansaruzi/hermex/pull/1936
[#1942]: https://github.com/uzairansaruzi/hermex/pull/1942
[#1941]: https://github.com/uzairansaruzi/hermex/pull/1941
[#1931]: https://github.com/uzairansaruzi/hermex/pull/1931

## [2.5.0] - 2026-12-10

Ready for Hermes 1.0. Stop now pauses a chat's queued prompts so you can resume
them, sandbox approvals name the folder or website they open, and a Settings
update shows the work it is waiting for, with Cancel and Force. Start a new chat
from Control Center, the Lock Screen or the Action Button, and send a share
into a chat you already have open. ([#1913], [#1909], [#1911], [#1910],
[#1887], [#1918])

### Added
- Start a new chat, or a new chat with voice, from Control Center, the Lock
  Screen or the Action Button. ([#1887])
- Send a share to an existing session, a Bot Chat or a group room instead of
  always starting a new session. ([#1918])
- On Hermes 1.0, Stop holds a chat's queued prompts instead of discarding them;
  tap Resume to send them. ([#1909])
- Folder and website approvals from the host's sandbox say which folder or site
  they open. ([#1911])
- A Hermes update started from Settings shows the running work it is waiting
  for, with Cancel Update and Force Update. ([#1910])
- See how long a Hermes chat's prompt cache stays warm: turn on Settings →
  Composer → Prompt Cache Timer, or check Chat settings. ([#1919])
- Connect to a Hermes host served under a URL path, such as
  `https://example.com/hermes`. ([#1890])
- Stop a stuck Kanban Card with Reclaim, or end its run with Terminate Run.
  ([#1888])
- A new host with no working model provider tells you to add one before the
  first chat fails. ([#1893])

### Changed
- Tasks, Skills and the session list's projects update on their own when the
  host changes them. ([#1885])
- Thinking and tool activity now appear in the order each round happened.
  ([#1877])
- The attachment camera focuses up close and adds pinch zoom, flash and a
  front/back flip. ([#1897])

### Fixed
- Conversations open on Hermes 1.0 hosts instead of failing with "Could Not
  Load Messages". ([#1906])
- Each Profile gets its own chat connection on Hermes 1.0 `hermes serve` and
  `hermes dashboard` hosts, so chats on other Profiles open. ([#1907])
- Internal queued prompts from Hermes Desktop no longer show as your messages.
  ([#1905])
- The Photos picker in the composer accepts taps on iOS 18 and drops the
  keyboard when it opens. ([#1914], [#1896])
- An open chat shows a prompt sent from another client and ends that turn when
  the host does. ([#1881])
- Tapping a staged file in a Hermes session previews it instead of showing "No
  Preview". ([#1889])
- A transcript picture retries after a dropped connection or busy host instead
  of staying "Media unavailable". ([#1829])
- Scrolling quickly past video replies no longer downloads every clip it
  passes. ([#1830])
- Drafts are no longer lost when the drafts file can't be read. ([#1880])
- A bot's Live Activity shows its tool count while the chat is open. ([#1882])
- Opt-in weekly usage reports send a week even when the app isn't opened the
  next week, and count New Chat control taps. ([#1895], [#1894])

[#1829]: https://github.com/uzairansaruzi/hermex/pull/1829
[#1830]: https://github.com/uzairansaruzi/hermex/pull/1830
[#1877]: https://github.com/uzairansaruzi/hermex/pull/1877
[#1880]: https://github.com/uzairansaruzi/hermex/pull/1880
[#1881]: https://github.com/uzairansaruzi/hermex/pull/1881
[#1882]: https://github.com/uzairansaruzi/hermex/pull/1882
[#1885]: https://github.com/uzairansaruzi/hermex/pull/1885
[#1887]: https://github.com/uzairansaruzi/hermex/pull/1887
[#1888]: https://github.com/uzairansaruzi/hermex/pull/1888
[#1889]: https://github.com/uzairansaruzi/hermex/pull/1889
[#1890]: https://github.com/uzairansaruzi/hermex/pull/1890
[#1893]: https://github.com/uzairansaruzi/hermex/pull/1893
[#1894]: https://github.com/uzairansaruzi/hermex/pull/1894
[#1895]: https://github.com/uzairansaruzi/hermex/pull/1895
[#1896]: https://github.com/uzairansaruzi/hermex/pull/1896
[#1897]: https://github.com/uzairansaruzi/hermex/pull/1897
[#1905]: https://github.com/uzairansaruzi/hermex/pull/1905
[#1906]: https://github.com/uzairansaruzi/hermex/pull/1906
[#1907]: https://github.com/uzairansaruzi/hermex/pull/1907
[#1909]: https://github.com/uzairansaruzi/hermex/pull/1909
[#1910]: https://github.com/uzairansaruzi/hermex/pull/1910
[#1911]: https://github.com/uzairansaruzi/hermex/pull/1911
[#1913]: https://github.com/uzairansaruzi/hermex/pull/1913
[#1914]: https://github.com/uzairansaruzi/hermex/pull/1914
[#1918]: https://github.com/uzairansaruzi/hermex/pull/1918
[#1919]: https://github.com/uzairansaruzi/hermex/pull/1919

## [2.4.0] - 2026-12-09

Stay in control while agents work across chats, Tasks, and branches. Answer
vault sign-in prompts directly in chat with a cross-chat "needs you" banner,
stop a running Task mid-flight, create a GitHub pull request from the Git menu,
steer an active delegated worker, and read group Bot Rooms in one flat
timeline. ([#1874], [#1872], [#1873], [#1871], [#1870])

### Added
- Answer the host's sign-in prompts directly in chat — one-time verification
  codes (with Messages AutoFill on the number pad), saving logins, and vault
  unlocks — plus a compact "<chat> needs you" banner on iPhone and iPad when
  another chat needs input or approval. ([#1874])
- Stop a running Hermes Task in flight while keeping its schedule, choose how
  missed runs are handled in the Task editor, and see why a stopped run ended
  in the Task header and run history. ([#1872])
- Create a GitHub pull request straight from the Git menu on any non-default
  branch when the host has `gh` ready. ([#1873])
- Send a mid-flight steering instruction to an individual active delegated worker
  from the Delegated Work sheet. ([#1871])
- `hermex-push` and `hermex-screen` now check GitHub for plugin updates without
  waiting for an app release, including `hermex-push` 0.8.2. ([#1850], [#1853],
  [#1848])

### Changed
- Group Bot Rooms now open as one chronological timeline with inline Reply
  instead of nested thread screens. ([#1870])

### Fixed
- Opening an earlier session in a compacted chain preserves any unsent draft
  from the latest session in that chain. ([#1869])
- Re-enabling push notifications right after removing the last server keeps
  APNs registered. ([#1867])
- Saved Live Activity push keys are cleaned up even when a turn ends without an
  active ActivityKit activity. ([#1866])
- Inline code spans stay intact in live reasoning headings. ([#1864])
- Cut-off or unlisted write errors no longer appear as changed files in the
  turn recap, and tapping an unmatched recap path no longer opens a root file's
  diff. ([#1865], [#1868])
- The restart prompt stays visible after updating `hermex-screen` until the
  host restarts. ([#1855])

[#1848]: https://github.com/uzairansaruzi/hermex/pull/1848
[#1850]: https://github.com/uzairansaruzi/hermex/pull/1850
[#1853]: https://github.com/uzairansaruzi/hermex/pull/1853
[#1855]: https://github.com/uzairansaruzi/hermex/pull/1855
[#1864]: https://github.com/uzairansaruzi/hermex/pull/1864
[#1865]: https://github.com/uzairansaruzi/hermex/pull/1865
[#1866]: https://github.com/uzairansaruzi/hermex/pull/1866
[#1867]: https://github.com/uzairansaruzi/hermex/pull/1867
[#1868]: https://github.com/uzairansaruzi/hermex/pull/1868
[#1869]: https://github.com/uzairansaruzi/hermex/pull/1869
[#1870]: https://github.com/uzairansaruzi/hermex/pull/1870
[#1871]: https://github.com/uzairansaruzi/hermex/pull/1871
[#1872]: https://github.com/uzairansaruzi/hermex/pull/1872
[#1873]: https://github.com/uzairansaruzi/hermex/pull/1873
[#1874]: https://github.com/uzairansaruzi/hermex/pull/1874

## [2.3.0] - 2026-12-04

Keep up with what your agents are doing. The session list shows a chat as
working while its subagents or background commands still run, filters to
Working, Unread or Draft chats, and marks them all read in one tap. ([#1766],
[#1767])

### Added
- Thinking and Fast are remembered for each model, so switching models brings
  back its settings, even when you pick one while a reply is running.
  ([#1770], [#1775])
- The host's notices show in the chat: credits, a slow agent start, a dropped
  model switch, and the sign-in link from `/login`. ([#1769])
- "Compacting context" shows while the host compacts a long chat, instead of a
  run that looks stalled. ([#1761])
- HTML code blocks get a View button, HTML files in Files open rendered, and a
  report the agent links to opens as a page. ([#1768], [#1714])
- A Hermes Desktop `::preview` widget shows inline in the chat. ([#1836])
- A video reply's card shows a frame of the clip. ([#1822])
- Choose which Tasks and Kanban notifications reach your phone (Off, Failures
  or All) in Settings › Notifications, with hermex-push 0.8 or later. ([#1837])
- The session list offers a hermex-push update as soon as one is released.
  ([#1807])
- Send with Return works with the on-screen keyboard too, so VoiceOver users
  can send without leaving the keyboard. ([#1799])
- Ukrainian (Українська). ([#1818])

### Changed
- **+ → Photos** opens Apple's photo picker with no permission prompt; Hermex
  receives only the photos you pick. ([#1811])
- Calmer screens: helper text that repeated what a control already says is gone
  across Settings, Notifications, Sessions, Chat, Tasks, Kanban and more.
  ([#1838], [#1839], [#1840], [#1841])
- Usage reports say whether a Hermes server is a Webapp or a dashboard.
  ([#1725])

### Fixed
- Reopening a Hermes chat mid-turn shows a running tool's card right away, and
  each reply once. ([#1835], [#1833])
- A Live Activity ends when its run finishes, even when the last push was lost
  or the app slept overnight. ([#1800], [#1802])
- When the host won't open or create a session, the chat says why instead of
  "Connection lost", and asks only once. ([#1809], [#1832])
- Asking the agent to change the theme no longer stalls the turn. ([#1759])
- `/rollback` undoes the agent's file changes on a gateway's Webapp, and
  `/resume <id>` opens that session. ([#1760], [#1798])
- Picking a model right after changing Thinking goes through. ([#1796])
- Host dictation into an empty draft keeps the transcript. ([#1812])
- Listen reads the whole reply with the on-device voice. ([#1820])
- A picture reply loads after you reopen the chat. ([#1817])
- A `MEDIA:` file whose path has spaces opens. ([#1831])
- Tasks › Ran Recently shows a stopped run as Stopped, not Completed. ([#1779])
- Files opens a file whose name starts or ends with a space. ([#1780])
- Pulling to refresh while the session list connects keeps the list. ([#1719])
- Zero-byte `MEDIA:` files save and share. ([#1720])
- A deleted Profile's Bot Chat and a deleted archived Bot Chat leave the
  offline cache. ([#1721], [#1722])
- No empty button in a chat's top-right corner. ([#1718])
- The iPad composer opens smoothly with a trackpad. ([#1813])
- Custom headers survive an upgrade even when moving them in the Keychain
  fails. ([#1791])

### Security
- A webui server's custom headers never follow a request to another origin.
  ([#1787])

[#1714]: https://github.com/uzairansaruzi/hermex/pull/1714
[#1718]: https://github.com/uzairansaruzi/hermex/pull/1718
[#1719]: https://github.com/uzairansaruzi/hermex/pull/1719
[#1720]: https://github.com/uzairansaruzi/hermex/pull/1720
[#1721]: https://github.com/uzairansaruzi/hermex/pull/1721
[#1722]: https://github.com/uzairansaruzi/hermex/pull/1722
[#1725]: https://github.com/uzairansaruzi/hermex/pull/1725
[#1759]: https://github.com/uzairansaruzi/hermex/pull/1759
[#1760]: https://github.com/uzairansaruzi/hermex/pull/1760
[#1761]: https://github.com/uzairansaruzi/hermex/pull/1761
[#1766]: https://github.com/uzairansaruzi/hermex/pull/1766
[#1767]: https://github.com/uzairansaruzi/hermex/pull/1767
[#1768]: https://github.com/uzairansaruzi/hermex/pull/1768
[#1769]: https://github.com/uzairansaruzi/hermex/pull/1769
[#1770]: https://github.com/uzairansaruzi/hermex/pull/1770
[#1775]: https://github.com/uzairansaruzi/hermex/pull/1775
[#1779]: https://github.com/uzairansaruzi/hermex/pull/1779
[#1780]: https://github.com/uzairansaruzi/hermex/pull/1780
[#1787]: https://github.com/uzairansaruzi/hermex/pull/1787
[#1791]: https://github.com/uzairansaruzi/hermex/pull/1791
[#1796]: https://github.com/uzairansaruzi/hermex/pull/1796
[#1798]: https://github.com/uzairansaruzi/hermex/pull/1798
[#1799]: https://github.com/uzairansaruzi/hermex/pull/1799
[#1800]: https://github.com/uzairansaruzi/hermex/pull/1800
[#1802]: https://github.com/uzairansaruzi/hermex/pull/1802
[#1807]: https://github.com/uzairansaruzi/hermex/pull/1807
[#1809]: https://github.com/uzairansaruzi/hermex/pull/1809
[#1811]: https://github.com/uzairansaruzi/hermex/pull/1811
[#1812]: https://github.com/uzairansaruzi/hermex/pull/1812
[#1813]: https://github.com/uzairansaruzi/hermex/pull/1813
[#1817]: https://github.com/uzairansaruzi/hermex/pull/1817
[#1818]: https://github.com/uzairansaruzi/hermex/pull/1818
[#1820]: https://github.com/uzairansaruzi/hermex/pull/1820
[#1822]: https://github.com/uzairansaruzi/hermex/pull/1822
[#1831]: https://github.com/uzairansaruzi/hermex/pull/1831
[#1832]: https://github.com/uzairansaruzi/hermex/pull/1832
[#1833]: https://github.com/uzairansaruzi/hermex/pull/1833
[#1835]: https://github.com/uzairansaruzi/hermex/pull/1835
[#1836]: https://github.com/uzairansaruzi/hermex/pull/1836
[#1837]: https://github.com/uzairansaruzi/hermex/pull/1837
[#1838]: https://github.com/uzairansaruzi/hermex/pull/1838
[#1839]: https://github.com/uzairansaruzi/hermex/pull/1839
[#1840]: https://github.com/uzairansaruzi/hermex/pull/1840
[#1841]: https://github.com/uzairansaruzi/hermex/pull/1841

## [2.2.0] - 2026-11-17

Agents can now show you what they made. An HTML report renders right in a
Hermes chat, in your theme, and `svg` and `mermaid` code blocks open as
pictures and diagrams. ([#1645], [#1649], [#1703])

### Added
- Connected Apps: connect apps like Notion and Slack to your Hermes agent from
  a server's Settings. ([#1631])
- A Home Screen widget opens a bot's chat in one tap. ([#1647])
- Bot Screen: a card shows in the chat while the agent uses its screen, in Bot
  Chats and sessions, and the chat header has a Screen button. ([#1634],
  [#1639], [#1641])
- Readable model names in place of raw ids. ([#1699])
- Hermes servers gain what webui had. In Settings: a Profile's default model,
  Message Count, Workspace and Clear Offline Cache. In Usage: a 24-hour window.
  In sessions: where a session came from, a switch to hide CLI and messaging
  sessions, a count on Archived, and Copy Deeplink. In chat: attach any file
  type, skills offered mid-sentence, and relative images in a reply. In
  Kanban: Only Mine, bulk Scheduled and Review, and Complete outside Review.
  ([#1682], [#1685], [#1686], [#1687], [#1688], [#1689], [#1690], [#1691])
- Send with Return on a hardware keyboard, off until you turn it on. ([#1656])
- Persian (فارسی). ([#1474])
- Optional weekly usage reports, off until you allow them: versions, feature
  use and counts, never message text, server addresses, credentials or file
  names. See exactly what is sent before you decide. ([#1659])
- A "Star Hermex on GitHub" card in the session list and a row in About.
  ([#1658])

### Changed
- Links like Gmail threads open in their app, not the in-app browser. ([#1642])
- The app icon supports the Clear and Tinted Home Screen looks. ([#1648])
- Faster: a Hermes session list reads its pages at the same time, and chat
  does less repeated work while a reply streams and as you type. ([#1626],
  [#1627], [#1628])
- On a Hermes chat the mic is a plain tap. ([#1626])
- Works with hermes-agent 0.23.1. ([#1630])

### Fixed
- Add Server no longer crashes on a Cloudflare Access header name. ([#1707])
- A reply stays visible when a delegation result follows it. ([#1708])
- New Session on a Hermes server starts in the selected project's folder, and
  each project keeps its own unsent draft. ([#1681], [#1709])
- `/workspace` and `/interrupt` run in a Hermes chat instead of being sent as
  text. ([#1684])
- A long paste sent with a typed line gives the session a title drawn from the
  paste. ([#1702])
- Photos sent from Hermex show as pictures in Hermes Desktop. ([#1646])
- The scroll-to-bottom arrow works after a send and mid-fling. ([#1680])
- Screens no longer jump just after they open, and the gap above the chat
  header on a folded iPhone Duo is gone. ([#1621], [#1653])
- A composer error can be dismissed, and clears when you type. ([#1695])
- The image lightbox's Share button opens the share sheet. ([#1697])
- Bot Screen says why when the host's desktop can't be captured, instead of
  reconnecting forever. ([#1636], [#1637])
- The Privacy Policy link opens the policy. ([#1667])
- webui: a `+` in a file path or search is no longer sent as a space, and a
  server behind a down Cloudflare tunnel falls back to the offline cache.
  ([#1626])
- Smaller fixes: a Task's paused state survives a late list read, a Hermes
  sign-out no longer returns to the old server's sign-in form after a switch,
  and three more animations respect Reduce Motion. ([#1626])

[#1474]: https://github.com/uzairansaruzi/hermex/pull/1474
[#1621]: https://github.com/uzairansaruzi/hermex/pull/1621
[#1626]: https://github.com/uzairansaruzi/hermex/pull/1626
[#1627]: https://github.com/uzairansaruzi/hermex/pull/1627
[#1628]: https://github.com/uzairansaruzi/hermex/pull/1628
[#1630]: https://github.com/uzairansaruzi/hermex/pull/1630
[#1631]: https://github.com/uzairansaruzi/hermex/pull/1631
[#1634]: https://github.com/uzairansaruzi/hermex/pull/1634
[#1636]: https://github.com/uzairansaruzi/hermex/pull/1636
[#1637]: https://github.com/uzairansaruzi/hermex/pull/1637
[#1639]: https://github.com/uzairansaruzi/hermex/pull/1639
[#1641]: https://github.com/uzairansaruzi/hermex/pull/1641
[#1642]: https://github.com/uzairansaruzi/hermex/pull/1642
[#1645]: https://github.com/uzairansaruzi/hermex/pull/1645
[#1646]: https://github.com/uzairansaruzi/hermex/pull/1646
[#1647]: https://github.com/uzairansaruzi/hermex/pull/1647
[#1648]: https://github.com/uzairansaruzi/hermex/pull/1648
[#1649]: https://github.com/uzairansaruzi/hermex/issues/1649
[#1653]: https://github.com/uzairansaruzi/hermex/pull/1653
[#1656]: https://github.com/uzairansaruzi/hermex/pull/1656
[#1658]: https://github.com/uzairansaruzi/hermex/pull/1658
[#1659]: https://github.com/uzairansaruzi/hermex/issues/1659
[#1667]: https://github.com/uzairansaruzi/hermex/pull/1667
[#1680]: https://github.com/uzairansaruzi/hermex/pull/1680
[#1681]: https://github.com/uzairansaruzi/hermex/pull/1681
[#1682]: https://github.com/uzairansaruzi/hermex/pull/1682
[#1684]: https://github.com/uzairansaruzi/hermex/pull/1684
[#1685]: https://github.com/uzairansaruzi/hermex/pull/1685
[#1686]: https://github.com/uzairansaruzi/hermex/pull/1686
[#1687]: https://github.com/uzairansaruzi/hermex/pull/1687
[#1688]: https://github.com/uzairansaruzi/hermex/pull/1688
[#1689]: https://github.com/uzairansaruzi/hermex/pull/1689
[#1690]: https://github.com/uzairansaruzi/hermex/pull/1690
[#1691]: https://github.com/uzairansaruzi/hermex/pull/1691
[#1695]: https://github.com/uzairansaruzi/hermex/pull/1695
[#1697]: https://github.com/uzairansaruzi/hermex/pull/1697
[#1699]: https://github.com/uzairansaruzi/hermex/pull/1699
[#1702]: https://github.com/uzairansaruzi/hermex/pull/1702
[#1703]: https://github.com/uzairansaruzi/hermex/pull/1703
[#1707]: https://github.com/uzairansaruzi/hermex/pull/1707
[#1708]: https://github.com/uzairansaruzi/hermex/pull/1708
[#1709]: https://github.com/uzairansaruzi/hermex/pull/1709

## [2.1.0] - 2026-11-09

Hermex now works with a Hermes Webapp ([#1341]). Add a host that serves its
dashboard from the gateway, sign in, and chats, sessions and rooms run over the
Webapp's session protocol. When a Webapp serves only one Profile, Hermex says
why and helps you fix it from the phone.

### Added
- Appearance: themes, an accent color, an app-wide font, text size, code
  display settings, and 15 looks for the Thinking slider. ([#1554], [#1589],
  [#1591], [#1593])
- Bot Screen (beta, off until you turn it on for a server): watch a bot work
  and take over for a login, CAPTCHA or 2FA step. ([#1578])
- Manage a server's plugins and browse the plugin marketplace from Settings.
  ([#1587])
- Hide the home rows you don't use on a Hermes server. ([#1596])
- 21 new bot avatars, and the host's model can draw new ones. ([#1553])
- Provider limits on Home Screen and Lock Screen widgets, and a small Live
  Activity layout for Apple Watch and CarPlay. ([#1515], [#1482])
- Workspace and Git: syntax-colored, wrapped diffs; jump to any changed file;
  comment on selected lines and send several in one prompt; review a branch's
  committed changes beside uncommitted ones and open its pull request; search
  Files across the whole workspace; view Markdown source and copy a file's path.
  Lockfiles and huge diffs start collapsed, and viewed files are remembered
  while a chat is open. ([#1458], [#1459], [#1460], [#1462], [#1464], [#1465],
  [#1466], [#1467], [#1468])
- Chat: large pasted text becomes an attachment you can view and edit before
  sending; a queued prompt shows as a pending bubble; answered questions stay
  readable; see the latest thought while the agent thinks; read the transcript
  while an approval waits; swipe between a message's images; see active
  subagents inline; and one text message you send offline waits for the chat
  to reconnect, returning to the composer if that takes over ten minutes or you
  leave the chat. ([#1447], [#1450], [#1451], [#1452], [#1513], [#1518],
  [#1557], [#1576], [#1595])
- Sessions waiting for you rise to the top, and a full swipe archives one.
  ([#1433], [#1441])
- Shortcuts can start a new chat with content filled in. ([#1485])
- Optimized for iPhone Duo, folded and unfolded. ([#1559], [#1597], [#1599])
- Help when something breaks: troubleshoot your Hermes agent from About, copy
  support details into Report a Problem, see the stages a failed connection
  reached, and keep crash and hang reports on the device. Open-source notices
  are under About. ([#1479], [#1483], [#1486], [#1490], [#1508])
- Choose browser sign-in on a password host. ([#1542])

### Changed
- One address-first Add Server sheet, at first launch and in Settings. ([#1543])
- The composer's controls sit in one fixed row, with Model settings. ([#1554])
- Tool groups say what they did, approval commands are explained in plain
  words, and a scheduled task's host prompt folds into a card. ([#1326],
  [#1446], [#1519])
- A calmer look: no divider lines between rows and no dark fade behind the
  composer. Live Activities match the host's colors and drop invented
  progress. ([#1478], [#1480], [#1613], [#1614])
- With a hardware keyboard, ⌘↩ matches the Send button and never sends
  half-composed text. ([#1428])
- Smoother streaming and long transcripts: media loads as it scrolls in, and
  the bot roster shows from cache while the inbox connects. ([#1424], [#1427],
  [#1443], [#1533], [#1541])
- Works with hermes-agent 0.23.0. ([#1572], [#1600])

### Fixed
- A chat with a very long inline-heavy paragraph no longer crashes on open.
  ([#1334])
- Chat keeps your place when text rewraps or you rotate, and rotation no longer
  lags on Plus and Max phones. ([#1514], [#1573])
- Reconnects: "Connection lost" clears after reconnecting, quick recoveries
  don't flash, a turn's cards stay in place, the composer stays editable
  offline, and lists say "Reconnecting". ([#1425], [#1438], [#1439], [#1521],
  [#1534])
- The composer stays above the keyboard when / or @ opens on short screens, a
  file-only draft queues mid-run, and dictation inserts at the caret. ([#1423],
  [#1549], [#1615])
- Replies follow Dynamic Type, RTL replies with code stay on screen, and MEDIA
  tags inside code are handled correctly. ([#1442], [#1546], [#1548], [#1562])
- Hermes: the `@` panel finds files in any folder; Memory stays on the host when
  a Profile's terminal is SSH; refused file reads show the host's reason; a
  downgrade is no longer offered as an update; a turn's committed work stays in
  its changes card; and errors no longer point Hermes users at the webui.
  ([#1432], [#1445], [#1463], [#1568], [#1570], [#1571])
- iPad: keyboard commands work on the Hermes home again, and the sidebar's gray
  bar is gone. ([#1431], [#1545])
- The network changing no longer leaves the gateway connection stale. ([#1430])
- A retried Card's age counts from its current run; Usage keeps the last limit
  cards when a refresh fails; the share sheet says which items it left out; and
  Live Activities keep updating from push. ([#1434], [#1488], [#1489], [#1569])
- Server First dictation records 24 kHz audio for clearer transcripts.
  ([#1356])
- The Bots and Sessions switch is balanced. ([#1345])

### Security
- Shortcuts no longer keep server URLs in the shared app group. ([#1560])

[#1326]: https://github.com/uzairansaruzi/hermex/pull/1326
[#1334]: https://github.com/uzairansaruzi/hermex/pull/1334
[#1341]: https://github.com/uzairansaruzi/hermex/issues/1341
[#1345]: https://github.com/uzairansaruzi/hermex/pull/1345
[#1356]: https://github.com/uzairansaruzi/hermex/pull/1356
[#1423]: https://github.com/uzairansaruzi/hermex/pull/1423
[#1424]: https://github.com/uzairansaruzi/hermex/pull/1424
[#1425]: https://github.com/uzairansaruzi/hermex/pull/1425
[#1427]: https://github.com/uzairansaruzi/hermex/pull/1427
[#1428]: https://github.com/uzairansaruzi/hermex/pull/1428
[#1430]: https://github.com/uzairansaruzi/hermex/pull/1430
[#1431]: https://github.com/uzairansaruzi/hermex/pull/1431
[#1432]: https://github.com/uzairansaruzi/hermex/pull/1432
[#1433]: https://github.com/uzairansaruzi/hermex/pull/1433
[#1434]: https://github.com/uzairansaruzi/hermex/pull/1434
[#1438]: https://github.com/uzairansaruzi/hermex/pull/1438
[#1439]: https://github.com/uzairansaruzi/hermex/pull/1439
[#1441]: https://github.com/uzairansaruzi/hermex/pull/1441
[#1442]: https://github.com/uzairansaruzi/hermex/pull/1442
[#1443]: https://github.com/uzairansaruzi/hermex/pull/1443
[#1445]: https://github.com/uzairansaruzi/hermex/pull/1445
[#1446]: https://github.com/uzairansaruzi/hermex/pull/1446
[#1447]: https://github.com/uzairansaruzi/hermex/pull/1447
[#1450]: https://github.com/uzairansaruzi/hermex/pull/1450
[#1451]: https://github.com/uzairansaruzi/hermex/pull/1451
[#1452]: https://github.com/uzairansaruzi/hermex/pull/1452
[#1458]: https://github.com/uzairansaruzi/hermex/pull/1458
[#1459]: https://github.com/uzairansaruzi/hermex/pull/1459
[#1460]: https://github.com/uzairansaruzi/hermex/pull/1460
[#1462]: https://github.com/uzairansaruzi/hermex/pull/1462
[#1463]: https://github.com/uzairansaruzi/hermex/pull/1463
[#1464]: https://github.com/uzairansaruzi/hermex/pull/1464
[#1465]: https://github.com/uzairansaruzi/hermex/pull/1465
[#1466]: https://github.com/uzairansaruzi/hermex/pull/1466
[#1467]: https://github.com/uzairansaruzi/hermex/pull/1467
[#1468]: https://github.com/uzairansaruzi/hermex/pull/1468
[#1478]: https://github.com/uzairansaruzi/hermex/pull/1478
[#1479]: https://github.com/uzairansaruzi/hermex/pull/1479
[#1480]: https://github.com/uzairansaruzi/hermex/pull/1480
[#1482]: https://github.com/uzairansaruzi/hermex/pull/1482
[#1483]: https://github.com/uzairansaruzi/hermex/pull/1483
[#1485]: https://github.com/uzairansaruzi/hermex/pull/1485
[#1486]: https://github.com/uzairansaruzi/hermex/pull/1486
[#1488]: https://github.com/uzairansaruzi/hermex/pull/1488
[#1489]: https://github.com/uzairansaruzi/hermex/pull/1489
[#1490]: https://github.com/uzairansaruzi/hermex/pull/1490
[#1508]: https://github.com/uzairansaruzi/hermex/pull/1508
[#1513]: https://github.com/uzairansaruzi/hermex/pull/1513
[#1514]: https://github.com/uzairansaruzi/hermex/pull/1514
[#1515]: https://github.com/uzairansaruzi/hermex/pull/1515
[#1518]: https://github.com/uzairansaruzi/hermex/pull/1518
[#1519]: https://github.com/uzairansaruzi/hermex/pull/1519
[#1521]: https://github.com/uzairansaruzi/hermex/pull/1521
[#1533]: https://github.com/uzairansaruzi/hermex/pull/1533
[#1534]: https://github.com/uzairansaruzi/hermex/pull/1534
[#1541]: https://github.com/uzairansaruzi/hermex/pull/1541
[#1542]: https://github.com/uzairansaruzi/hermex/pull/1542
[#1543]: https://github.com/uzairansaruzi/hermex/pull/1543
[#1545]: https://github.com/uzairansaruzi/hermex/pull/1545
[#1546]: https://github.com/uzairansaruzi/hermex/pull/1546
[#1548]: https://github.com/uzairansaruzi/hermex/pull/1548
[#1549]: https://github.com/uzairansaruzi/hermex/pull/1549
[#1553]: https://github.com/uzairansaruzi/hermex/pull/1553
[#1554]: https://github.com/uzairansaruzi/hermex/pull/1554
[#1557]: https://github.com/uzairansaruzi/hermex/pull/1557
[#1559]: https://github.com/uzairansaruzi/hermex/pull/1559
[#1560]: https://github.com/uzairansaruzi/hermex/pull/1560
[#1562]: https://github.com/uzairansaruzi/hermex/pull/1562
[#1568]: https://github.com/uzairansaruzi/hermex/pull/1568
[#1569]: https://github.com/uzairansaruzi/hermex/pull/1569
[#1570]: https://github.com/uzairansaruzi/hermex/pull/1570
[#1571]: https://github.com/uzairansaruzi/hermex/pull/1571
[#1572]: https://github.com/uzairansaruzi/hermex/pull/1572
[#1573]: https://github.com/uzairansaruzi/hermex/pull/1573
[#1576]: https://github.com/uzairansaruzi/hermex/pull/1576
[#1578]: https://github.com/uzairansaruzi/hermex/pull/1578
[#1587]: https://github.com/uzairansaruzi/hermex/pull/1587
[#1589]: https://github.com/uzairansaruzi/hermex/pull/1589
[#1591]: https://github.com/uzairansaruzi/hermex/pull/1591
[#1593]: https://github.com/uzairansaruzi/hermex/pull/1593
[#1595]: https://github.com/uzairansaruzi/hermex/pull/1595
[#1596]: https://github.com/uzairansaruzi/hermex/pull/1596
[#1597]: https://github.com/uzairansaruzi/hermex/pull/1597
[#1599]: https://github.com/uzairansaruzi/hermex/pull/1599
[#1600]: https://github.com/uzairansaruzi/hermex/pull/1600
[#1613]: https://github.com/uzairansaruzi/hermex/pull/1613
[#1614]: https://github.com/uzairansaruzi/hermex/pull/1614
[#1615]: https://github.com/uzairansaruzi/hermex/pull/1615

## [2.0.0] - 2026-10-30

Hermex now talks to Hermes directly ([#713]). Add a Hermes host as a server and
chats, Sessions, Tasks, Kanban, Skills, Memory, Usage, Files and Git all run
against it, with no webui in between. webui servers are now legacy: they keep
working and get fixes, and new features go to Hermes.

### Added
- Chat in a Hermes session: stream replies; answer approvals, questions, sudo
  and secret prompts; attach images and documents, with thumbnails and previews
  of sent files and of replies' images, audio, files and documents; and use
  /goal, /btw, background, and slash commands with autocomplete. The agent can
  send images and files into Hermes chats and bot chats, and bot chat
  attachments work on Windows hosts. ([#1020], [#1022], [#1023], [#1024],
  [#1033], [#1039], [#1055], [#1154], [#1279], [#1323])
- Pick the model, Profile, reasoning, personality and fast mode from the Hermes
  composer, and pause or resume a loop or heartbeat from the goal menu.
  ([#1034], [#1037], [#1150], [#1172])
- Hermes sessions: list, open and search them, and page long transcripts with
  tool output. Rename, pin, archive, delete, export, branch and duplicate a
  session; edit, regenerate, undo, retry, compress and clear inside one.
  Projects show as folder lanes, scheduled sessions have their own section,
  and sessions stay readable offline. Session edits and Move to Hermes work
  with Hermes 0.22.3 and later, including hosts that run a separate gateway.
  ([#1076], [#1094], [#1097], [#1098], [#1099], [#1100], [#1101], [#1105],
  [#1106], [#1297], [#1301], [#1302], [#1336])
- A Hermes server's home switches between Bots and Sessions from a bottom bar,
  with a Profile filter and a new-chat button that float over the list. On
  iPad, the home is a sidebar beside the open chat. ([#1108], [#1251],
  [#1316])
- Every Hermes chat shows the plan and the turn's outcome, lets you follow and
  interrupt delegated work, and shows Hermes Desktop task and app-connection
  cards. ([#1157], [#1160], [#1162])
- Files and Git in Hermes chats: browse and preview workspace files, find them
  with `@`, choose a working folder, and see Git status, stage, discard,
  commit, push and switch branches. With the hermex-push plugin, also Fetch,
  Pull and New branch. ([#1119], [#1120], [#1123], [#1130], [#1136], [#1137],
  [#1233], [#1243], [#1262])
- Tasks on Hermes: create and manage them, Run Now with a running state the
  server confirms, and read run history and output, script-only Tasks
  included. ([#1057], [#1061], [#1064], [#1348])
- Kanban on Hermes: boards and Cards with live updates, and changes to both.
  ([#1056], [#1059], [#1063])
- Skills, Memory and Usage on Hermes: browse and toggle skills and open their
  linked files, edit memory and soul, and read Insights. With the hermex-push
  plugin, Usage shows provider limits. ([#1077], [#1078], [#1080], [#1086],
  [#1242])
- Listen to replies in the host's voice, or the phone's when the host can't
  speak. Pause and scrub in the app or on the Lock Screen, and change speed in
  the app. Dictation uses the host's speech-to-text. ([#1082], [#1087],
  [#1246], [#1353])
- Update Hermes, and add, replace or remove a Profile's API keys, from
  Settings. ([#1083], [#1319])
- Hermes sessions open from everywhere a webui session does: links that name
  their server, push taps that land on the exact session, Live Activities that
  tap through and stay current, New Chat Shortcuts, and the share extension.
  ([#1026], [#1185], [#1188], [#1190], [#1192], [#1195], [#1209], [#1211],
  [#1240])
- Move to Hermes: each webui server asks once whether to move its chats,
  drafts and push pairing to a Hermes host, then keeps a banner on its chat
  list. The move uses the normal Hermes sign-in, browser sign-in and custom
  headers included. It scans before it changes anything, can be paused and
  resumed safely, and old links and entry points follow the moved chats. When
  it finishes, it offers to move the next webui server or remove the old one.
  ([#1220], [#1221], [#1222], [#1223], [#1224], [#1225], [#1231], [#1269],
  [#1270], [#1271], [#1273])
- Onboarding offers a setup prompt for a Hermes dashboard. ([#1183])
- Sign in to Hermes hosts that use browser sign-in (OIDC). Tested so far only
  through a password host's browser sign-in, not against a real OIDC provider.
  ([#1247], [#1248])
- Sign in to a Hermes dashboard that needs no password, with a warning that
  anyone who can reach its address can use the agent. ([#1315])
- Bot Mode: a bot's chat opens in the regular chat from every entry point, with
  its avatar pill, rules and @mentions, stays readable offline, and follows a
  Bot Chat the host replaces. ([#1151], [#1164], [#1166], [#1346])

### Changed
- Settings opens on a short index: your servers, then Appearance, Composer,
  Chat, Notifications and General. Each server's settings live on its own page,
  and Chat's three thinking and tool card toggles are one Thinking & Tools
  picker. ([#1255], [#1259])
- Hermes Sessions and chats show what's cached right away while the host
  connects, then update from the host. ([#1258])
- Hermes is the default when adding a server, with no Bot Mode opt-in. Settings
  marks webui servers Legacy, and Bot Mode now only adds the Bots row on webui
  servers. ([#1239])
- Connecting to a Hermes dashboard at a saved webui server's address offers to
  replace that webui server. ([#1032])
- Streamed text appears in word-boundary steps instead of fading in word by
  word, so a fast reply no longer trickles in behind the agent. ([#1128],
  [#1131])
- Bot Mode no longer has time separators, quick replies or reactions. ([#1159])

### Fixed
- Dictating into the composer no longer crashes the app. ([#1304])
- Entering a saved Hermes server's address in onboarding opens that server
  instead of saying it's already configured. ([#1332])
- When iOS notifications are off, Response Complete Alerts offers Open
  Settings. ([#1330])
- Two dollar amounts on one line no longer turn the text between them into
  math. ([#1337])
- Retry on a failed Hermes turn no longer removes a turn another device sent
  after it. ([#1324])
- Connecting to a Hermes gateway's own listener says it isn't supported yet,
  instead of failing every chat with unclear errors. ([#1347])
- A compressed webui session that rejects a send opens its continuation, with
  the unsent message in the composer. ([#1284])
- The chat's Files button is round again on iOS 26. ([#1251])
- A bot keeps its own animated face after Hermes Desktop opens Bots. ([#1275])
- Approval cards no longer stop arriving after the approval stream's connection
  drops. ([#1206])
- A finished reply's header and footer no longer overlap its first and last
  lines. ([#1245])
- A Hermes chat reconnects when the host reclaims an idle session, instead of
  failing the next send. ([#1234])
- Push setup on a Hermes host that hasn't loaded the hermex-push plugin yet
  shows the restart card instead of failing or an HTTP 404, and removing one of
  two saved entries for the same host no longer stops the other's pushes.
  ([#1184], [#1238])
- An approval answer the host can't confirm keeps the card answerable with a
  warning, and an approval with malformed choices offers only Deny. ([#1103],
  [#1104])

### Security
- A redirect to another host can no longer carry a sign-in password there.
  Hermex refuses to follow it. ([#1282])

[#713]: https://github.com/uzairansaruzi/hermex/issues/713
[#1020]: https://github.com/uzairansaruzi/hermex/pull/1020
[#1022]: https://github.com/uzairansaruzi/hermex/pull/1022
[#1023]: https://github.com/uzairansaruzi/hermex/pull/1023
[#1024]: https://github.com/uzairansaruzi/hermex/pull/1024
[#1026]: https://github.com/uzairansaruzi/hermex/pull/1026
[#1032]: https://github.com/uzairansaruzi/hermex/pull/1032
[#1033]: https://github.com/uzairansaruzi/hermex/pull/1033
[#1034]: https://github.com/uzairansaruzi/hermex/pull/1034
[#1037]: https://github.com/uzairansaruzi/hermex/pull/1037
[#1039]: https://github.com/uzairansaruzi/hermex/pull/1039
[#1055]: https://github.com/uzairansaruzi/hermex/pull/1055
[#1056]: https://github.com/uzairansaruzi/hermex/pull/1056
[#1057]: https://github.com/uzairansaruzi/hermex/pull/1057
[#1059]: https://github.com/uzairansaruzi/hermex/pull/1059
[#1061]: https://github.com/uzairansaruzi/hermex/pull/1061
[#1063]: https://github.com/uzairansaruzi/hermex/pull/1063
[#1064]: https://github.com/uzairansaruzi/hermex/pull/1064
[#1076]: https://github.com/uzairansaruzi/hermex/pull/1076
[#1077]: https://github.com/uzairansaruzi/hermex/pull/1077
[#1078]: https://github.com/uzairansaruzi/hermex/pull/1078
[#1080]: https://github.com/uzairansaruzi/hermex/pull/1080
[#1082]: https://github.com/uzairansaruzi/hermex/pull/1082
[#1083]: https://github.com/uzairansaruzi/hermex/pull/1083
[#1086]: https://github.com/uzairansaruzi/hermex/pull/1086
[#1087]: https://github.com/uzairansaruzi/hermex/pull/1087
[#1094]: https://github.com/uzairansaruzi/hermex/pull/1094
[#1097]: https://github.com/uzairansaruzi/hermex/pull/1097
[#1098]: https://github.com/uzairansaruzi/hermex/pull/1098
[#1099]: https://github.com/uzairansaruzi/hermex/pull/1099
[#1100]: https://github.com/uzairansaruzi/hermex/pull/1100
[#1101]: https://github.com/uzairansaruzi/hermex/pull/1101
[#1103]: https://github.com/uzairansaruzi/hermex/pull/1103
[#1104]: https://github.com/uzairansaruzi/hermex/pull/1104
[#1105]: https://github.com/uzairansaruzi/hermex/pull/1105
[#1106]: https://github.com/uzairansaruzi/hermex/pull/1106
[#1108]: https://github.com/uzairansaruzi/hermex/pull/1108
[#1119]: https://github.com/uzairansaruzi/hermex/pull/1119
[#1120]: https://github.com/uzairansaruzi/hermex/pull/1120
[#1123]: https://github.com/uzairansaruzi/hermex/pull/1123
[#1128]: https://github.com/uzairansaruzi/hermex/pull/1128
[#1130]: https://github.com/uzairansaruzi/hermex/pull/1130
[#1131]: https://github.com/uzairansaruzi/hermex/pull/1131
[#1136]: https://github.com/uzairansaruzi/hermex/pull/1136
[#1137]: https://github.com/uzairansaruzi/hermex/pull/1137
[#1150]: https://github.com/uzairansaruzi/hermex/pull/1150
[#1151]: https://github.com/uzairansaruzi/hermex/pull/1151
[#1154]: https://github.com/uzairansaruzi/hermex/pull/1154
[#1157]: https://github.com/uzairansaruzi/hermex/pull/1157
[#1159]: https://github.com/uzairansaruzi/hermex/pull/1159
[#1160]: https://github.com/uzairansaruzi/hermex/pull/1160
[#1162]: https://github.com/uzairansaruzi/hermex/pull/1162
[#1164]: https://github.com/uzairansaruzi/hermex/pull/1164
[#1166]: https://github.com/uzairansaruzi/hermex/pull/1166
[#1172]: https://github.com/uzairansaruzi/hermex/pull/1172
[#1183]: https://github.com/uzairansaruzi/hermex/pull/1183
[#1184]: https://github.com/uzairansaruzi/hermex/pull/1184
[#1185]: https://github.com/uzairansaruzi/hermex/pull/1185
[#1188]: https://github.com/uzairansaruzi/hermex/pull/1188
[#1190]: https://github.com/uzairansaruzi/hermex/pull/1190
[#1192]: https://github.com/uzairansaruzi/hermex/pull/1192
[#1195]: https://github.com/uzairansaruzi/hermex/pull/1195
[#1206]: https://github.com/uzairansaruzi/hermex/pull/1206
[#1209]: https://github.com/uzairansaruzi/hermex/pull/1209
[#1211]: https://github.com/uzairansaruzi/hermex/pull/1211
[#1220]: https://github.com/uzairansaruzi/hermex/pull/1220
[#1221]: https://github.com/uzairansaruzi/hermex/pull/1221
[#1222]: https://github.com/uzairansaruzi/hermex/pull/1222
[#1223]: https://github.com/uzairansaruzi/hermex/pull/1223
[#1224]: https://github.com/uzairansaruzi/hermex/pull/1224
[#1225]: https://github.com/uzairansaruzi/hermex/pull/1225
[#1231]: https://github.com/uzairansaruzi/hermex/pull/1231
[#1233]: https://github.com/uzairansaruzi/hermex/pull/1233
[#1234]: https://github.com/uzairansaruzi/hermex/pull/1234
[#1238]: https://github.com/uzairansaruzi/hermex/pull/1238
[#1239]: https://github.com/uzairansaruzi/hermex/pull/1239
[#1240]: https://github.com/uzairansaruzi/hermex/pull/1240
[#1242]: https://github.com/uzairansaruzi/hermex/pull/1242
[#1243]: https://github.com/uzairansaruzi/hermex/pull/1243
[#1245]: https://github.com/uzairansaruzi/hermex/pull/1245
[#1246]: https://github.com/uzairansaruzi/hermex/pull/1246
[#1247]: https://github.com/uzairansaruzi/hermex/pull/1247
[#1248]: https://github.com/uzairansaruzi/hermex/pull/1248
[#1251]: https://github.com/uzairansaruzi/hermex/pull/1251
[#1255]: https://github.com/uzairansaruzi/hermex/pull/1255
[#1258]: https://github.com/uzairansaruzi/hermex/pull/1258
[#1259]: https://github.com/uzairansaruzi/hermex/pull/1259
[#1262]: https://github.com/uzairansaruzi/hermex/pull/1262
[#1269]: https://github.com/uzairansaruzi/hermex/pull/1269
[#1270]: https://github.com/uzairansaruzi/hermex/pull/1270
[#1271]: https://github.com/uzairansaruzi/hermex/pull/1271
[#1273]: https://github.com/uzairansaruzi/hermex/pull/1273
[#1275]: https://github.com/uzairansaruzi/hermex/pull/1275
[#1279]: https://github.com/uzairansaruzi/hermex/pull/1279
[#1282]: https://github.com/uzairansaruzi/hermex/pull/1282
[#1284]: https://github.com/uzairansaruzi/hermex/pull/1284
[#1297]: https://github.com/uzairansaruzi/hermex/pull/1297
[#1301]: https://github.com/uzairansaruzi/hermex/pull/1301
[#1302]: https://github.com/uzairansaruzi/hermex/pull/1302
[#1304]: https://github.com/uzairansaruzi/hermex/pull/1304
[#1315]: https://github.com/uzairansaruzi/hermex/pull/1315
[#1316]: https://github.com/uzairansaruzi/hermex/pull/1316
[#1319]: https://github.com/uzairansaruzi/hermex/pull/1319
[#1323]: https://github.com/uzairansaruzi/hermex/pull/1323
[#1324]: https://github.com/uzairansaruzi/hermex/pull/1324
[#1330]: https://github.com/uzairansaruzi/hermex/pull/1330
[#1332]: https://github.com/uzairansaruzi/hermex/pull/1332
[#1336]: https://github.com/uzairansaruzi/hermex/pull/1336
[#1337]: https://github.com/uzairansaruzi/hermex/pull/1337
[#1346]: https://github.com/uzairansaruzi/hermex/pull/1346
[#1347]: https://github.com/uzairansaruzi/hermex/pull/1347
[#1348]: https://github.com/uzairansaruzi/hermex/pull/1348
[#1353]: https://github.com/uzairansaruzi/hermex/pull/1353

## [1.9.0] - 2026-10-04

### Added
- Lock Hermex with Face ID or the device passcode. The lock is off until
  enabled, and the app switcher hides chats while it is on.
- PDFs, Office and iWork documents, and other files Hermex can't preview open
  in Quick Look, up to 25 MB, from Files, chat file links, and attachments.
- Chat settings to dismiss the keyboard after sending and to start reading a
  completed response from its beginning.
- Press ↑ on a hardware keyboard to recall your last message; staged documents
  show a preview instead of a generic icon.
- Approval cards say what Allow session and Always allow cover.
- Push: Settings offers hermex-push plugin updates and can restart Hermes from
  the phone after one. Banners name the bot and use the phone's language.
- Bot Mode: answer password-vault, save-login, and 2FA prompts on the phone;
  open and reply inside room threads; see who is in a new group chat; copy a
  reply from its footer; and save or share a previewed attachment.
- Bot Mode: add a Hermes host as its own server from onboarding or Settings,
  with custom headers for hosts behind Cloudflare Access or another proxy.

### Changed
- Tapping a finished Live Activity removes it.
- Listen uses the server's saved text-to-speech voice and provider. Very long
  responses, or a failed server request, still fall back to on-device speech.
- Retained draft attachments share a 200 MB storage budget, reclaiming the
  oldest unused copies first.
- Bot Mode keeps its connection through Control Center and banners, and closes
  it when Hermex moves to the background.

### Fixed
- After a Hermes Agent update, sends refused until Hermes WebUI restarts
  explain the problem and offer a fix prompt instead of a raw HTTP 409.
- A long /goal notice no longer hides the newest tool calls and replies.
- Long transcript text stays behind the navigation bar instead of overlapping
  the title.
- Inline LaTeX renders sub- and superscripts and tuples accurately.
- Dictation keeps the screen awake and its orientation while recording.
- A queued keyboard dismissal no longer interrupts newer typing.
- Live Activity taps open the session on the server that owns it. A stale Bot
  activity that is waiting on you says so instead of "Not connected".
- Bot Mode: failed turns say why, a rejected password opens the sign-in form,
  sign-in errors name the real problem, withdrawn requests say why, and a
  pasted dashboard link is accepted. Reattaching mid-turn keeps the running
  turn's tool rows and reasoning. Hosts older than Hermes 0.21.3 are refused
  with an explanation.
- Push plugin updates work on current Hermes without a terminal prompt, and a
  slow plugin check no longer overwrites an update's result.

## [1.8.0] - 2026-10-01

### Added
- Long-press Send during a session run to choose Queue, Steer, or Stop and send
  for that message without changing the default.
- File-edit tool rows show added and removed line counts and expandable diffs.
  Diff and patch code blocks also highlight additions and deletions.
- Web links open in an in-app Safari sheet, and forked chats link back to their
  parent session.
- The working pill shows elapsed time, and long user messages can be folded.
- Undo a session archive from its confirmation toast. Search sessions with
  multiple words in any order, and switch chats with iPad keyboard shortcuts.
- Bot Mode: Tapback reactions that sync with Hermes Desktop, editable
  quick-reply chips, message timestamps, and Desktop sections in the inbox.
  Move bots between sections from the phone.
- Bot Mode: answer requests to connect an app, and view host status on the
  Hermes connection screen. Working bots and bots waiting for an answer sort
  first in the inbox; chat titles also show waiting and failed states.
- A notification prompt after the first run starts, and a Send Test
  Notification button in Settings for push-paired servers.

### Changed
- Chat opening, typing, streaming, and scrolling do less repeated work. Code
  highlighting runs off the main thread, transcript image caches have memory
  limits, and large workspace Markdown and diff previews render lazily.
- Bot replies use the streaming renderer, finished Bot turns fold behind a
  Worked for row, and Bot Chat uses the session chat's haptics. Working bot
  faces settle into a still pose after a short animation.
- Chat has a comfortable reading width on larger screens, clearer table edges,
  smoother Send and Stop transitions, autocomplete selection feedback, and a
  shorter landscape composer.
- Session times update while the list is idle. The list restores the last chat
  sooner, the iPad sidebar keeps its state when switching chats, and Kanban
  keeps the loaded board when returning from a card or refreshing in the
  background.
- Shared-file imports, cache writes, model picking, networking, and Live
  Activity updates use less memory or do less repeated work.
- The support link now points to memberships.

### Fixed
- Session streams wait while offline and reconnect when the network returns,
  showing Waiting for network instead of exhausting retries.
- Queued messages survive leaving a chat mid-run. A refused steering request
  no longer stops the active run.
- New chats use the selected profile; chats started from the session list
  under a project filter join that project. Sessions refresh on foregrounding.
- The composer stays above the keyboard after returning from Files, and
  dismissing a chat no longer unexpectedly restores keyboard focus. Camera
  dismissal does less work on the main thread.
- Local reply notifications name and open the right chat and include failed
  runs. Approval and question push alerts still arrive during a Live Activity,
  with Time Sensitive approval alerts supported through Focus. Denied
  notification permission is reported accurately.
- Bot approvals and questions work with Hermes 0.21.4, and app-connection
  responses use the shape expected by 0.21.4 and 0.21.5 hosts. Credential
  prompts support Password AutoFill and clear the previous request's secret.
- Bot host identity survives address changes, and tapping the Bot transcript
  dismisses the keyboard.
- Plain HTTP connections work with local hostnames and Tailscale addresses.
  On-device dictation tries the user's other languages when the current locale
  has no model.
- Session rows no longer pulse a redundant streaming dot, and transcript link
  rows avoid unnecessary redraws.
- App and share-extension privacy manifests declare required-reason APIs.

## [1.7.0] - 2026-09-24

### Added
- Bot Mode (beta, off until enabled in Settings): connect directly to a Hermes
  agent host and chat with its bots from a Bots inbox. Create, duplicate,
  edit, and delete bots, including their face, model, capabilities, and
  instructions. Follow tools, reasoning, and delegated work live; steer,
  queue, or interrupt a working bot; answer approvals, questions, and
  credential prompts; send attachments; mention teammates and files with `@`
  and skills with `/`; dictate on-device; search bots and messages; and take
  part in group rooms.
- Optional push notifications through an open-source relay you can self-host.
  Notification text is encrypted on your Hermes host and decrypted only on
  the iPhone. Turn them on from the Hermes connection screen and tune them
  under Settings > Interaction. Tapping a notification opens the right
  session or bot.
- Live Activities for working bots and WebUI runs keep updating while the
  phone is locked, and show tool counts and how fresh the update is.
- Session rows show unread replies.
- Select text in responses and ask Hermex about the selection.
- Steering hints appear inline in the transcript.
- A custom photo and camera picker for attachments.
- The Usage screen shows provider account limits.
- An optional "Buy Uzi a coffee" link, and rating requests at quiet moments.

### Fixed
- Live streams resume from the last event after a reconnect, and the reconnect
  probe retries after a transport drop.
- Pending approvals stay visible across stream transitions, and clarification
  requests stay above the keyboard.
- Long conversations scroll with less lag and do less math formatting work.
- Native composer text gestures and manual composer scrolling work again, and
  the profile chip stays inside the composer.
- Attachment thumbnails are cached per server.
- Reduce Motion is honored in chat, Git toasts, and onboarding.
- Interface strings added since 1.6 that showed in English in every language
  are now translated.

## [1.6.0] - 2026-09-05

### Added
- Redesigned chat transcript: settled tool calls, live tool activity, and
  thinking render as compact log rows, finished turns fold behind one
  elapsed-time row, a working-for counter sits at the transcript tail, and
  each message carries a timestamp and copy button. Expanded rows are capped at
  a scrollable window and new rows fade in.
- Pill-shaped Liquid Glass composer with a toolbar row when focused, combined
  model and effort controls with provider glyphs, and haptics for disclosures,
  copies, and Git actions.
- Reference workspace files from the composer with `@path` chips.
- Slash and skill autocomplete triggers at the caret, ranks by match quality,
  and shows a picked skill as a chip in the composer and in the sent bubble.
- Workspace file tree that loads lazily, a syntax-coloured source viewer for
  files, file-type icons, and chat file links that open in the viewer.
- Git review surface that shows every changed file in one diff.
- Markdown workspace images render inline and zoom in a full-bleed viewer;
  Markdown files render in workspace previews.
- Tasks list rebuilt as an agenda with filters, row actions, and recent runs
  across all tasks; Task Detail redesigned with per-task run history and a
  model, provider, and profile picker.
- Insights rebuilt as a Usage screen with a window chart.
- Session rows show Approval, Input, and Working states, and search results
  show why they matched.
- `/clear` clears the session's server-side history.
- Settings > Default Model and Default Profile share the composer's model
  picker; Providers gets matching glyphs and list chrome.
- The clarification card pins above the composer.
- Attachments can be sent without composer text.

### Changed
- Reasoning effort changes are scoped to the session instead of applying
  globally.
- The "Checking stream" chip and status polls stay hidden while transport
  heartbeats are fresh.
- HTTP 403 responses surface the server's reason.

### Fixed
- Partial streams survive relaunch, foreground stream recovery no longer races
  itself, and late events after a response completes are ignored.
- Unsent composer text, attachments, and settings persist as drafts.
- The default model persists with its provider and the picker exposes the full
  model catalog.
- Trusted-header and OIDC sign-in report their real state, and stale auth
  status is invalidated when the URL or headers change during onboarding.
- Incoming shares are transactional and no longer leave half-staged imports.
- "Working for" and "Worked for" count from the server's turn start.
- Transcript scroll position survives reloads and disclosure toggles, and
  auto-follow is an explicit latch.
- CLI and messaging sessions can be continued from the app, and duplicating a
  session uses the server's duplicate endpoint instead of branching.
- Kanban restores the browsed Board per server after relaunch, and the Board
  picker stays visible for long Board names.
- Server First dictation runs until the user stops it, and oversized
  transcription uploads are rejected before they fail.
- Inline assignment math renders correctly.
- Streaming thinking stays responsive, cached-message lookups are batched, and
  settled Markdown math layouts are cached.

## [1.5.0] - 2026-08-04

### Added
- Kanban boards: browse cards by status column, view card detail with comments
  and operational history, create and edit cards, move cards through their
  workflow, act on many cards at once with accessible bulk actions, manage
  boards with shared active-board controls, preview and run the dispatcher from
  a toolbar sheet, and stay current through live updates with offline
  reconciliation.
- Settings toggles to hide unused parts of the app: session-list entries
  (Tasks, Kanban, Skills, Memory, Insights, Active Profile, Projects) and chat
  controls (Files button, Git actions). Everything stays visible by default.
- Opt-in response speed metrics.
- Public open-source release of the Hermex codebase.

### Fixed
- Interrupted backend streams now recover instead of stalling the response.
- Opening a transcript no longer jitters.
- Reopening a chat bounds the cached transcript instead of loading it all.
- Deep-linked sessions no longer lose the race to last-session restore.
- The file browser keeps the latest directory navigation.
- The session list refreshes after returning from a new chat.
