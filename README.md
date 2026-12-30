# Deploy and Host FreeScout on Railway

[![Deploy on Railway](https://railway.com/button.svg)](https://railway.com/deploy/freescout-server?referralCode=sLjDXb&utm_medium=integration&utm_source=button&utm_campaign=freescout-server)

[FreeScout](https://github.com/freescout-help-desk/freescout) is a free, open-source help desk and shared inbox, a self-hosted alternative to Help Scout and Zendesk. Your team answers customer email together from one place: every message becomes a conversation that can be assigned, noted, tagged and followed, with saved replies and customer history. This template builds FreeScout 1.8.257 from its release with MariaDB, creates your administrator account so nobody else can claim the site, and runs the scheduler that fetches mail and sends replies.

## About Hosting FreeScout

**Sign in.** Wait for the first deploy, open the FreeScout service's domain and sign in with `ADMIN_EMAIL` and the generated `ADMIN_PASSWORD` from the service's **Variables** tab. Set your own `ADMIN_EMAIL` before deploying if you can; otherwise change it under your profile. If you forget the password, set a new `ADMIN_PASSWORD` in Railway: that administrator gets it at the next start.

**Connect a mailbox.** **Manage > Mailboxes > New Mailbox**, then **Connection Settings**. Under **Fetching Emails**, enter your mail server's IMAP details (for example `imap.gmail.com`, port 993, SSL, with an app password). FreeScout checks it every minute and turns new mail into conversations. Fetching works on every Railway plan.

**Sending replies needs SMTP, and Railway opens outbound SMTP on the Pro plan and above only.** On Pro, choose **SMTP** under **Sending Emails** in the same mailbox and enter your provider's server (and do the same under **Manage > Settings > Mail Settings** for FreeScout's own notifications). The other two methods, PHP mail() and Sendmail, have no mail server behind them in this container. On Free, Trial and Hobby, FreeScout still collects and organizes your mail, but replies, agent notifications and invitations are not delivered: [Railway's email notes](https://docs.railway.com/networking/outbound-networking#email-delivery).

**Your team.** **Manage > Users > New User**. Without email, untick **Send an invite email** and set the person's password yourself. Nobody can sign up on their own.

## Common Use Cases

- A shared support@ or info@ inbox that several people answer without stepping on each other
- Customer support with assignments, internal notes, saved replies and follow-ups
- Moving off Help Scout, Zendesk or Freshdesk to a help desk you host yourself
- Several brands or departments, each with its own mailbox and team

## Dependencies for FreeScout Hosting

- MariaDB (included, private)
- An IMAP mailbox to fetch from, and an SMTP server to send through (Railway Pro)

### Deployment Dependencies

- [FreeScout on GitHub](https://github.com/freescout-help-desk/freescout)
- [FreeScout wiki: mailbox settings, FAQ, modules](https://github.com/freescout-help-desk/freescout/wiki)
- [Template source on GitHub](https://github.com/two-workspaces/freescout-server)

### Implementation Details

- **Two services.** FreeScout (Apache with PHP 8.4) and MariaDB. The same container runs FreeScout's scheduler every minute, as upstream asks cron to: it fetches mail, runs the queue that sends replies and notifications, and cleans up.
- **No web installer.** The database is installed and the administrator created before the site opens, and FreeScout's installer and maintenance pages are removed. There is no public sign-up.
- **Your data:** conversations, customers, users and settings are in MariaDB on its volume. Attachments, photos, installed modules, sessions and the settings FreeScout keeps in its `.env` file are on the FreeScout service's volume at `/data`. Redeploys and upgrades keep both.
- **Keep `APP_KEY`.** It encrypts the mailboxes' stored passwords. If it ever changes, the site shows a page that says so instead of starting.
- **Sign-in limit:** FreeScout slows down repeated wrong passwords per address and visitor; the template passes it the visitor's real address.
- **A clear page instead of a crash loop:** if a variable is malformed, MariaDB refuses the credentials, the volume is missing or the service has too little memory, the domain shows a page that says what to fix.
- **Custom domain:** add it to the FreeScout service and set `APP_URL` to `https://your-domain`. FreeScout answers only for the host in `APP_URL`.
- **Modules:** **Manage > Modules** installs official and community modules; they are kept on the volume. Modules are PHP code that runs with the site's rights, so install only ones you trust.
- **Private addresses are refused.** FreeScout won't connect a mailbox to a private or internal address (protection against server-side request forgery). To fetch from or send through a mail server in the same Railway project, add `APP_REMOTE_HOST_WHITE_LIST` with its private ranges, for example `10.0.0.0/8,fd00::/8`.
- **Attachment links** carry a long secret token, so that links in emails work: whoever has a link can download that one file without signing in. Without the token the file is refused.
- **Uploads:** attachments up to 32 MB by default; set `PHP_UPLOAD_LIMIT` (megabytes) to change it.
- **Time zone and language:** choose them in **Manage > Settings**. A service variable `APP_TIMEZONE` or `APP_LOCALE` overrides that page.
- **Memory:** FreeScout fits the 0.5 GB of the smallest plan with room to spare: about 0.1 GB at rest and 0.15 GB with eight people working while a 15 MB email is sent and fetched. MariaDB uses about 0.1 GB. Apache's worker count follows the service's memory limit, so a larger limit serves more people at once.
- **Upgrades:** the template pins a FreeScout release, and FreeScout's built-in updater is off: new releases are tested and pushed to the template's repository, and Railway offers them to your deploys as an update. Migrations run on the next boot.

## Why Deploy FreeScout on Railway?

Railway is a singular platform to deploy your infrastructure stack. Railway will host your infrastructure so you don't have to deal with configuration, while allowing you to vertically and horizontally scale it.

By deploying FreeScout on Railway, you are one step closer to supporting a complete full-stack application with minimal burden. Host your servers, databases, AI agents, and more on Railway.

---

This is an independent community template, not affiliated with or endorsed by the FreeScout project. FreeScout is licensed under the AGPL-3.0 and is used here with one database fix taken from upstream ahead of its next release; the template's own files are MIT licensed, and its icon is its own.
