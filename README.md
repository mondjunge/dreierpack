# dreierpack

Apache + PHP, MariaDB and Mailpit for local development on Windows — started
by one script. phpMyAdmin is included and can be switched off.

No installer, no Windows services, no tray icon, no bundled extras. One folder,
one PowerShell script, one config file. Delete the folder and it is gone.

![The live view: the dreierpack logo, a panel with the running services and their addresses, and the keys to control them](docs/screenshot.png)

## Getting started

1. Download or clone this repository to a folder of your choice.
2. Open a terminal in that folder and run `.\dp start` — or double-click
   `start.cmd`.

The first start downloads the current versions of all programs (about
170 MB) from their official sources. After that, starting takes a few seconds.

`dp start` ends in the live view shown above. Leave it with `Q`; the services
keep running until you stop them.

Put your project into `www\` and open <http://localhost>.

**Requirements:** Windows 10 or 11 (64-bit). Apache and PHP need the
[Microsoft Visual C++ Redistributable](https://aka.ms/vc14/vc_redist.x64.exe),
which most machines already have; dreierpack tells you if it is missing.

## Commands

| Command | What it does |
| --- | --- |
| `dp` | Open the live view |
| `dp start [service ...]` | Start everything, or only the named services, then open the live view |
| `dp stop [service ...]` | Stop everything, or only the named services |
| `dp restart [service ...]` | Stop and start; picks up config changes |
| `dp status` | Print once what is installed and running |
| `dp update [--check]` | Update to the newest versions (`--check` only looks) |
| `dp install` | Download without starting anything |
| `dp logs <name> [-f]` | Show a log: `apache`, `access`, `php`, `mariadb`, `mailpit` |
| `dp ssl [remove]` | Switch on [HTTPS](#https) with a certificate of your own, or off again |
| `dp php ...` | PHP command line, using the same `php.ini` as the web server |
| `dp mysql ...` | MariaDB client, logged in as `root` |

Services are `apache`, `mariadb` and `mailpit` (`web`, `db` and `mail` work too).

To call `dp` from anywhere, add the dreierpack folder to your `PATH`.

### The live view

The live view takes over the terminal window, refreshes every second and gives
the window back unchanged when you leave it.

| Key | What it does |
| --- | --- |
| `S` | Stop all services, or start them when none is running |
| `R` | Restart all services |
| `1` `2` `3` | Start or stop Apache, MariaDB, Mailpit on its own |
| `W` `P` `M` | Open the website, phpMyAdmin, the mail inbox in the browser |
| `L` | Show the end of a log below the panel; press again for the next log |
| `Q` or `Esc` | Leave; the services keep running |
| `X` | Stop all services and leave |

The services do not depend on the live view or the terminal: close the window
and they keep running. `dp start -d` starts them without opening the live view.
When the output is piped or redirected, `dp` prints plain text and returns.

## Configuration

[`config.psd1`](config.psd1) lists every setting with its default. To change
one, create `config.local.psd1` next to it containing only what you want
different:

```powershell
@{
    Php     = '8.4'
    DocRoot = 'D:\projects\shop\public'
    Ports   = @{ Http = 8080 }
    PhpIni  = @{ 'date.timezone' = 'Europe/Berlin' }
}
```

Then run `dp restart`. Your file is ignored by git, so pulling a new dreierpack
version never touches your settings.

You can set versions, ports, the document root, the Apache modules, the PHP
extensions, any `php.ini` value, more names for the HTTPS certificate and
whether phpMyAdmin is included. For everything else, edit the files in
`templates\` — the real config files in `etc\` are regenerated from them on
every start.

## Updating

```
> dp update --check

  apache      2.4.71-261112   up to date
  php         8.5.12          -> 8.5.13
              PHP 8.6 exists - set Php = '8.6' in config.local.psd1 to switch
  mariadb     11.8.10         up to date
  mailpit     1.34.0          up to date
  phpmyadmin  5.2.3           up to date
```

`dp update` installs what is new and restarts only the affected services.

PHP and MariaDB stay on the release line from your config (`8.5`, `11.8`), so
an update never surprises you with a new major version. To move to a new line,
change the config and run `dp update`. When MariaDB changes its line, your data
directory is copied to `backups\` first. MariaDB cannot go back to an older
line with existing data.

## HTTPS

```
> dp ssl
```

That is all it takes for <https://localhost>. `dp ssl` creates a certificate
authority (CA) of your own, lets it sign a certificate for `localhost`, your
machine's name and its network addresses, and tells Apache to use it. Plain
HTTP keeps working next to it.

Windows asks once whether to trust the new CA. Say yes, and Chrome and Edge on
this machine show the lock without a warning. Firefox keeps a list of its own:
if it still warns, import `data\ssl\ca.crt` in its certificate settings. No
administrator rights, and nothing to download - the certificates are made with
the `openssl.exe` that comes with Apache.

### Phones and other machines

A browser only allows service workers, web push, the camera and the like on a
page it considers secure. `http://localhost` counts, `http://192.168.1.20` does
not - which is where HTTPS becomes useful beyond the lock. Set `Lan = $true`,
and install the CA once on each device. `dp ssl` prints the address to open
there:

```
http://<address of your machine>/dreierpack-ca.crt
```

- **Android:** download it, then open Settings, search for "CA certificate"
  and install the file. Chrome accepts it; Firefox only with "Use third party
  CA certificates" switched on in its secret settings.
- **iOS:** open the address in Safari and allow the profile, install it in
  Settings, then switch it on under General > About > Certificate Trust
  Settings. iOS delivers web push only to pages added to the Home Screen.

After that `https://<address of your machine>` works there. Whether a device
also finds your machine by name depends on your router; the certificate covers
the name, `<name>.local` and the name with your network's suffix.

### Details

- **It keeps itself valid.** When your machine gets another address or name,
  or the certificate is about to expire, the next `dp start` or `dp restart`
  issues a new one. The CA stays the same, so no device has to install
  anything again.
- **More names:** list them in `SslNames`, for example
  `SslNames = @('shop.test', '*.shop.test')`.
- **Another port:** `Ports = @{ Https = 8443 }`. The port is only opened once
  `dp ssl` has run.
- **`dp ssl --no-trust`** does the same but leaves the Windows certificate
  store alone.
- **`dp ssl remove`** takes the CA out of Windows, deletes the certificates
  and switches HTTPS off.
- **Keep `data\ssl\ca.key` to yourself.** Whoever has that file can create
  certificates your devices accept for any website. It never leaves that
  folder and is ignored by git. If it got out, run `dp ssl remove` and delete
  the CA on your devices.

## Good to know

- **Database:** user `root`, no password, host `127.0.0.1`. The server only
  accepts connections from your own machine.
- **phpMyAdmin:** <http://localhost/phpmyadmin> opens straight into the
  database as `root`, without a login page. Apache serves it to your own
  machine only, even with `Lan = $true`. Set `PhpMyAdmin = $false` to leave it
  out.
- **Plain output:** set the environment variable `NO_COLOR` and `dp` prints
  plain text without colors and without the live view, also in a terminal.
- **PHP for other tools:** Composer, your IDE or build scripts can call
  `bin\php\php.exe` directly. It uses the same settings as the web server.
- **Mail:** PHP's `mail()` is delivered to Mailpit. Nothing leaves your
  machine. If your framework sends by SMTP itself, point it at `127.0.0.1`,
  port `1025`, no encryption, no login.
- **HTTPS from PHP:** curl and `file_get_contents()` verify certificates
  against Mozilla's CA list plus the Windows certificate store, so company
  proxies and local CAs such as mkcert work.
- **Keys in PHP:** `openssl_pkey_new()` works in Apache and in `dp php`, so
  creating key pairs (VAPID keys for web push, for example) needs no setup.
  A tool that calls `bin\php\php.exe` directly has to set the environment
  variable `OPENSSL_CONF` to `bin\php\extras\ssl\openssl.cnf` for that.
- **Network:** everything listens on localhost only. Set `Lan = $true` to open
  the web server and the database to your network.
- **Port in use:** if another program (IIS, XAMPP, Laragon, Skype ...) holds a
  port, `dp start` names it. Stop that program or change the port.

## Where things are

| Folder | Content |
| --- | --- |
| `www\` | Your projects (the default document root) |
| `data\` | Databases, stored mails and the HTTPS certificates — **back this up** |
| `bin\` | The downloaded programs; safe to delete, `dp install` restores it |
| `etc\` | Generated config files |
| `logs\` | Log files |
| `templates\` | Templates for the generated config files |
| `backups\` | Copies of the database directory made before a MariaDB line change |

To uninstall, run `dp stop` and delete the folder.

## Where the programs come from

dreierpack contains no binaries. It downloads them from:

- Apache: [Apache Lounge](https://www.apachelounge.com/download/) — the Windows
  build the PHP project recommends
- PHP: [downloads.php.net](https://downloads.php.net/~windows/releases/)
  (thread-safe x64 build)
- MariaDB: [mariadb.org](https://mariadb.org/download/)
- Mailpit: [GitHub releases](https://github.com/axllent/mailpit/releases)
- phpMyAdmin: [phpmyadmin.net](https://www.phpmyadmin.net/downloads/)

Downloads of PHP, MariaDB, Mailpit and phpMyAdmin are verified against the SHA-256
checksums their publishers provide. Apache Lounge offers none in a
machine-readable form, so that download relies on HTTPS alone.

## License

[MIT](LICENSE). The downloaded programs keep their own licenses.
