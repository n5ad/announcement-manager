<?php
/*
 * globalplay.php
 * Updated July 2026 — auth gated; safe escaping
 * Modified by N5AD
 * Fix: pass node as first argument to playglobal.sh
 */
require_once __DIR__ . '/auth_check.inc.php';

if ($_SERVER['REQUEST_METHOD'] !== 'POST') {
    http_response_code(405);
    echo "Method not allowed.";
    exit;
}

if (empty($_POST['file'])) {
    echo "No file specified.";
    exit;
}

$base = basename($_POST['file']);
$base_name = pathinfo($base, PATHINFO_FILENAME);

// Node is required
$node = trim($_POST['node'] ?? '');
if ($node === '' || $node === 'all' || !preg_match('/^[0-9]+$/', $node)) {
    echo "A specific numeric node is required for global play.";
    exit;
}

$play_path = '/mp3/' . $base_name;
$play_script = '/etc/asterisk/local/playglobal.sh';

if (!is_executable($play_script)) {
    echo "playglobal.sh not found or not executable at $play_script.";
    exit;
}

$cmd = 'sudo ' . escapeshellarg($play_script) . ' '
     . escapeshellarg($node) . ' '
     . escapeshellarg($play_path);
exec($cmd . ' 2>&1', $output, $retval);

if ($retval === 0) {
    echo "Global playback started for '$base_name' on node $node (MP3/WAV from /mp3/).";
} else {
    $error_msg = implode("\n", $output);
    echo "Failed to play '$base_name' globally.\nCode: $retval\nCmd: $cmd\nOutput: $error_msg";
}
?>
