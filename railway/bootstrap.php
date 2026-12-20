<?php
// What FreeScout's web installer does after the migrations, from the command line and as the
// web server's user, before Apache opens.
//   php bootstrap.php admin -> creates the administrator from ADMIN_EMAIL, ADMIN_PASSWORD,
//                              ADMIN_FIRST_NAME and ADMIN_LAST_NAME when there is no user yet.
//                              On later boots, a changed ADMIN_PASSWORD becomes that
//                              administrator's password (a way back in for a forgotten one);
//                              an unchanged one does nothing, so a password changed in
//                              FreeScout stays.
use App\User;
use Illuminate\Support\Facades\DB;

if (PHP_SAPI !== 'cli') {
    exit(1);
}
chdir('/var/www/html');
require '/var/www/html/vendor/autoload.php';
$app = require '/var/www/html/bootstrap/app.php';
$app->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap();

function fail(string $message): never
{
    fwrite(STDERR, $message . "\n");
    exit(1);
}

if (($argv[1] ?? '') !== 'admin') {
    exit(64);
}

$state_dir = '/data/.railway';
@mkdir($state_dir, 0700, true);
$password = (string) getenv('ADMIN_PASSWORD');
// What is kept on the volume is a keyed hash, not the password.
$fingerprint = hash_hmac('sha256', $password, 'freescout-admin-password:' . config('app.key'));
$fingerprint_file = "$state_dir/admin-password";
$id_file = "$state_dir/admin-id";

if (User::count() === 0) {
    $user = new User;
    $user->first_name = getenv('ADMIN_FIRST_NAME') ?: 'Admin';
    $user->last_name = getenv('ADMIN_LAST_NAME') ?: 'User';
    $user->email = mb_strtolower(trim((string) getenv('ADMIN_EMAIL')));
    $user->role = User::ROLE_ADMIN;
    $user->status = User::STATUS_ACTIVE;
    $user->invite_state = User::INVITE_STATE_ACTIVATED;
    $user->setPassword($password);
    DB::transaction(function () use ($user) {
        if (!$user->save()) {
            fail('The administrator was not saved.');
        }
    });
    if (User::where('role', User::ROLE_ADMIN)->count() !== 1) {
        fail('The administrator was not saved.');
    }
    file_put_contents($id_file, $user->id . "\n");
    file_put_contents($fingerprint_file, $fingerprint . "\n");
    echo "administrator {$user->email} created\n";
    exit(0);
}

$last = is_readable($fingerprint_file) ? trim((string) file_get_contents($fingerprint_file)) : '';
if ($last === '') {
    // A site installed some other way: remember the current value, change nothing.
    file_put_contents($fingerprint_file, $fingerprint . "\n");
    exit(0);
}
if (hash_equals($last, $fingerprint)) {
    exit(0);
}

$id = is_readable($id_file) ? (int) trim((string) file_get_contents($id_file)) : 0;
$user = ($id ? User::find($id) : null)
    ?? User::where('email', mb_strtolower(trim((string) getenv('ADMIN_EMAIL'))))->first();
if (!$user || $user->role != User::ROLE_ADMIN) {
    fail('ADMIN_PASSWORD has changed, but the administrator it belongs to was not found (deleted, or no longer an administrator, and no administrator has the address in ADMIN_EMAIL), so no password was changed.');
}
$user->setPassword($password);
$user->status = User::STATUS_ACTIVE;
$user->save();
file_put_contents($id_file, $user->id . "\n");
file_put_contents($fingerprint_file, $fingerprint . "\n");
echo "ADMIN_PASSWORD changed: it is now the password of {$user->email}\n";
exit(0);
