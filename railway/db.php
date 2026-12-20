<?php
// Database checks for the Railway entrypoint, with PDO.
//   php db.php check   -> exit 0 connected, 2 credentials or database refused, 3 unreachable.
//                         Prints the state and whether an install was begun and not finished:
//                         "installed", "empty" (no tables) or "unfinished" (tables, but no
//                         users), then " marked" when the marker table is there.
//   php db.php begin   -> creates the marker table before an install starts
//   php db.php finish  -> drops it once the install has finished
//   php db.php reset   -> drops every table of an install that never finished, so it can
//                         start over; exit 5 (and nothing dropped) when the database holds
//                         users, mailboxes, conversations or customers
const MARKER = 'railway_install_unfinished';
$host = getenv('DB_HOST') ?: '';
$port = getenv('DB_PORT') ?: '3306';
$name = getenv('DB_DATABASE') ?: '';
try {
    $db = new PDO("mysql:host=$host;port=$port;dbname=$name;charset=utf8mb4",
        getenv('DB_USERNAME') ?: '', getenv('DB_PASSWORD') ?: '', [
            PDO::ATTR_TIMEOUT => 5,
            PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
        ]);
} catch (PDOException $e) {
    $code = $e->errorInfo[1] ?? 0;
    echo $code ? "$code " . preg_replace('/^SQLSTATE\[\w+\] \[\d+\] /', '', $e->getMessage()) : $e->getMessage(), "\n";
    // 1044/1045: the server answered and refused these credentials; 1049: no such database.
    exit(in_array($code, [1044, 1045, 1049, 1698], true) ? 2 : 3);
}

$mode = $argv[1] ?? '';

$tables = $db->prepare('SELECT table_name, table_type FROM information_schema.tables WHERE table_schema = ?');
$tables->execute([$name]);
$tables = $tables->fetchAll(PDO::FETCH_KEY_PAIR);
$marked = isset($tables[MARKER]);
unset($tables[MARKER]);
$rows = fn (string $table): int => isset($tables[$table]) ? (int) $db->query("SELECT COUNT(*) FROM `$table`")->fetchColumn() : 0;
// The wrapper creates the administrator as the last step of an install, so a database with
// tables and no user is an install that never finished.
$state = !$tables ? 'empty' : ($rows('users') ? 'installed' : 'unfinished');

if ($mode === 'check') {
    echo $state, $marked ? ' marked' : '', "\n";
    exit(0);
}
if ($mode === 'begin') {
    $db->exec('CREATE TABLE IF NOT EXISTS `' . MARKER . '` (started_at DATETIME NOT NULL)');
    $db->exec('INSERT INTO `' . MARKER . '` VALUES (UTC_TIMESTAMP())');
    exit(0);
}
if ($mode === 'finish') {
    $db->exec('DROP TABLE IF EXISTS `' . MARKER . '`');
    exit(0);
}
if ($mode === 'reset') {
    // Checked here again, whatever the caller decided: nothing is dropped from a database
    // that holds anything an owner put in.
    foreach (['users', 'mailboxes', 'conversations', 'threads', 'customers', 'attachments'] as $table) {
        if ($rows($table)) {
            echo "its $table table is not empty\n";
            exit(5);
        }
    }
    // The marker table stays: if this is cut short too, the next boot carries on.
    $db->exec('SET FOREIGN_KEY_CHECKS = 0');
    foreach ($tables as $table => $type) {
        $db->exec(($type === 'VIEW' ? 'DROP VIEW' : 'DROP TABLE') . ' `' . str_replace('`', '``', $table) . '`');
    }
    echo count($tables), "\n";
    exit(0);
}
exit(64);
