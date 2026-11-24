<?php
// dreierpack welcome page. Delete it or replace it with your project.

if (isset($_GET['phpinfo'])) {
    phpinfo();
    exit;
}

$mailpit = $_SERVER['DREIERPACK_MAILPIT_URL'] ?? 'http://localhost:8025';
$phpMyAdmin = $_SERVER['DREIERPACK_PHPMYADMIN_URL'] ?? null;
$dbPort = (int) ini_get('mysqli.default_port') ?: 3306;

$dbVersion = null;
$dbError = 'The mysqli extension is not enabled.';
if (function_exists('mysqli_connect')) {
    mysqli_report(MYSQLI_REPORT_OFF);
    $db = @mysqli_connect('127.0.0.1', 'root', '', '', $dbPort);
    $dbVersion = $db ? mysqli_get_server_info($db) : null;
    $dbError = $db ? null : mysqli_connect_error();
}

$mailSent = null;
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    $mailSent = @mail('you@example.test', 'Hello from dreierpack', "PHP mail() works.\n");
}

$e = fn ($text) => htmlspecialchars((string) $text, ENT_QUOTES);
?>
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>dreierpack</title>
<style>
  :root { color-scheme: light dark; --line: #8884; --dim: #888; --ok: #2a9d5c; --bad: #d1495b; }
  body { font: 16px/1.5 system-ui, sans-serif; max-width: 40rem; margin: 12vh auto; padding: 0 1rem; }
  h1 { font-size: 1.4rem; margin: 0 0 1.5rem; }
  dl { display: grid; grid-template-columns: 7rem 1fr; margin: 0; border-top: 1px solid var(--line); }
  dt, dd { margin: 0; padding: .7rem 0; border-bottom: 1px solid var(--line); }
  dt { color: var(--dim); }
  small { color: var(--dim); display: block; }
  .ok::before, .bad::before { content: ""; display: inline-block; width: .55rem; height: .55rem; border-radius: 50%; margin-right: .5rem; }
  .ok::before { background: var(--ok); }
  .bad::before { background: var(--bad); }
  form { display: inline; }
  button { font: inherit; cursor: pointer; }
  p { color: var(--dim); margin-top: 1.5rem; }
  code { font-size: .9em; }
</style>
</head>
<body>
<h1>dreierpack is running</h1>
<dl>
  <dt>Apache</dt>
  <dd class="ok"><?= $e($_SERVER['SERVER_SOFTWARE'] ?? 'Apache') ?></dd>

  <dt>PHP</dt>
  <dd class="ok"><?= $e(PHP_VERSION) ?> &middot; <a href="?phpinfo">phpinfo()</a></dd>

  <dt>MariaDB</dt>
  <?php if ($dbVersion): ?>
  <dd class="ok"><?= $e($dbVersion) ?>
    <?php if ($phpMyAdmin): ?>&middot; <a href="<?= $e($phpMyAdmin) ?>">phpMyAdmin</a><?php endif ?>
    <small>127.0.0.1:<?= $dbPort ?> &middot; user <code>root</code>, no password</small></dd>
  <?php else: ?>
  <dd class="bad">not reachable on port <?= $dbPort ?>
    <small><?= $e($dbError) ?></small></dd>
  <?php endif ?>

  <dt>Mailpit</dt>
  <dd class="<?= $mailSent === false ? 'bad' : 'ok' ?>">
    <a href="<?= $e($mailpit) ?>">Open the inbox</a> &middot;
    <form method="post"><button>Send a test mail</button></form>
    <?php if ($mailSent === true): ?><small>Sent - it is in the inbox now.</small><?php endif ?>
    <?php if ($mailSent === false): ?><small>mail() failed - is Mailpit running?</small><?php endif ?>
  </dd>
</dl>
<p>This is <code><?= $e(__FILE__) ?></code>. Put your project into this folder.</p>
</body>
</html>
