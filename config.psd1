@{
    # dreierpack configuration.
    #
    # Don't edit this file - put your changes into "config.local.psd1" next to
    # it (same format, only the keys you want to change). That file is ignored
    # by git, so updating dreierpack never overwrites your settings.
    #
    # Changes take effect on the next "dp restart".

    # --- Versions -----------------------------------------------------------
    # A release line ('8.5') or 'latest'. "dp update" stays inside the line and
    # only tells you when a newer line exists - switching is your decision.
    Php     = '8.5'
    MariaDb = '11.8'
    # Apache and Mailpit always follow their latest stable release.

    # --- Network ------------------------------------------------------------
    # $false = reachable from this machine only. $true opens the web server and
    # the database to your network (Mailpit always stays local).
    Lan = $false

    Ports = @{
        Http    = 80       # http://localhost
        Https   = 443      # https://localhost - only used after "dp ssl"
        MariaDb = 3306
        Smtp    = 1025     # PHP mail() is delivered here
        MailUi  = 8025     # Mailpit inbox: http://localhost:8025
    }

    # --- Web ----------------------------------------------------------------
    # Document root. Relative to this folder, or an absolute path.
    DocRoot = 'www'

    # Apache modules to load (mod_<name>.so).
    ApacheModules = @(
        'alias', 'authz_core', 'authz_host', 'autoindex', 'deflate', 'dir',
        'env', 'expires', 'filter', 'headers', 'log_config', 'mime',
        'negotiation', 'rewrite', 'setenvif'
    )

    # HTTPS ("dp ssl"): the certificate covers localhost, this machine's name
    # and its network addresses. More names or addresses go here, for example
    # @('shop.test', '*.shop.test').
    SslNames = @()

    # --- PHP ----------------------------------------------------------------
    # Extensions to enable (php_<name>.dll). Order matters: mbstring before exif.
    PhpExtensions = @(
        'curl', 'fileinfo', 'gd', 'intl', 'mbstring', 'exif', 'mysqli',
        'openssl', 'pdo_mysql', 'pdo_sqlite', 'sqlite3', 'sodium', 'zip'
    )

    # Extra php.ini settings. They are applied on top of PHP's own
    # "php.ini-development".
    PhpIni = @{
        'date.timezone'       = 'UTC'
        'memory_limit'        = '512M'
        'upload_max_filesize' = '128M'
        'post_max_size'       = '128M'
    }

    # --- phpMyAdmin ---------------------------------------------------------
    # http://localhost/phpmyadmin - logged in as root, no login page. Only
    # reachable from this machine. $false: neither downloaded nor served.
    PhpMyAdmin = $true

    # --- Services -----------------------------------------------------------
    # What "dp start" starts. Remove one and it is neither downloaded nor run.
    Services = @('apache', 'mariadb', 'mailpit')
}
