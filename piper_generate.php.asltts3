<?php
// piper_generate.php - Uses asl-tts to generate WAV in /mp3/

if ($_SERVER['REQUEST_METHOD'] !== 'POST') {
    http_response_code(405);
    echo "Method not allowed.";
    exit;
}

$text     = trim($_POST['text'] ?? '');
$filename = basename(trim($_POST['filename'] ?? ''));

if (!$text || !$filename) {
    echo "Missing text or filename.";
    exit;
}

if (!preg_match('/^[a-zA-Z0-9_-]+$/', $filename)) {
    echo "Invalid filename. Use only letters, numbers, hyphen, or underscore.";
    exit;
}

// Output path in /mp3/
$out_path = "/mp3/$filename";

// Same command that worked for you, just pointing at /mp3/
$cmd = "sudo -u asterisk asl-tts -n 654582 -t " . escapeshellarg($text) .
       " -F wav -f " . escapeshellarg($out_path);

exec($cmd . " 2>&1", $output, $retval);

if ($retval === 0) {
    echo "Success! Generated $filename.wav in /mp3/";
} else {
    echo "Failed to generate announcement.\n" . implode("\n", $output);
}
?>
