<?php
// Router for `php -S` while FreeScout isn't running: every path gets the page that says why.
// A final notice answers the health check with 200, so the deploy stays up showing the page
// instead of restarting in a loop. The placeholder shown while the database starts or
// FreeScout installs answers it with 503: Railway must not call a deploy healthy before
// FreeScout really runs.
header('Cache-Control: no-store');
$waiting = file_exists('/tmp/railway-notice/waiting');
if (parse_url($_SERVER['REQUEST_URI'] ?? '/', PHP_URL_PATH) === '/healthz') {
    http_response_code($waiting ? 503 : 200);
    header('Content-Type: text/plain');
    echo $waiting ? "starting\n" : "notice\n";
    return true;
}
header('Content-Type: text/html; charset=utf-8');
readfile('/tmp/railway-notice/index.html');
return true;
