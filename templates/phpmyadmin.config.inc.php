<?php
// Template for phpMyAdmin. dreierpack fills in the {{PLACEHOLDERS}} and writes
// the result to bin/phpmyadmin/config.inc.php on every start - edit this file,
// not the result.

// Straight in as root, no login page. Fine for a database that only listens
// on this machine; Apache refuses phpMyAdmin to everyone else.
$cfg['Servers'][1]['host'] = '127.0.0.1';
$cfg['Servers'][1]['port'] = '{{DB_PORT}}';
$cfg['Servers'][1]['auth_type'] = 'config';
$cfg['Servers'][1]['user'] = 'root';
$cfg['Servers'][1]['password'] = '';
$cfg['Servers'][1]['AllowNoPassword'] = true;

$cfg['TempDir'] = '{{TMP}}/phpmyadmin';

// dreierpack updates phpMyAdmin ("dp update"), and the optional bookmark/
// history tables are not set up - no need to be told on every page.
$cfg['VersionCheck'] = false;
$cfg['PmaNoRelation_DisableWarning'] = true;
