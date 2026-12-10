<?php
/*
 * list_cron.php
 * Reads www-data user crontab and returns node + scope.
 * Day-of-week is converted to letter abbreviations for display.
 */
require_once __DIR__ . '/auth_check.inc.php';

header('Content-Type: application/json');

/**
 * Convert numeric day-of-week (and ranges/lists) to letter abbreviations.
 * 0/7 → S, 1 → M, 2 → T, 3 → W, 4 → TH, 5 → F, 6 → Sa
 */
function announcement_mgr_dow_to_letters(string $dow): string {
    $map = [
        '0' => 'S', '7' => 'S',
        '1' => 'M',
        '2' => 'T',
        '3' => 'W',
        '4' => 'TH',
        '5' => 'F',
        '6' => 'Sa',
    ];

    $dow = trim($dow);
    if ($dow === '' || $dow === '*') {
        return $dow;
    }

    $parts = explode(',', $dow);
    $out = [];
    foreach ($parts as $part) {
        $part = trim($part);
        if ($part === '') {
            continue;
        }

        // range or range/step: 1-5 or 1-5/2
        if (preg_match('/^(\d+)-(\d+)(?:\/(\d+))?$/', $part, $m)) {
            $lo = $map[$m[1]] ?? $m[1];
            $hi = $map[$m[2]] ?? $m[2];
            $converted = $lo . '-' . $hi;
            if (!empty($m[3])) {
                $converted .= '/' . $m[3];
            }
            $out[] = $converted;
            continue;
        }

        // single number or number/step
        if (preg_match('/^(\d+)(?:\/(\d+))?$/', $part, $m)) {
            $letter = $map[$m[1]] ?? $m[1];
            $converted = $letter;
            if (!empty($m[2])) {
                $converted .= '/' . $m[2];
            }
            $out[] = $converted;
            continue;
        }

        // already letters or unknown — leave as-is
        $out[] = $part;
    }
    return implode(',', $out);
}

$cron = shell_exec('crontab -l 2>/dev/null');
if ($cron === null || trim($cron) === '') {
    echo json_encode([]);
    exit;
}

$lines = explode("\n", $cron);
$entries = [];
$last_comment = "";

foreach ($lines as $line) {
    $line = trim($line);
    if ($line === "") continue;

    if (strpos($line, '# Announcement:') === 0) {
        $last_comment = trim(str_replace('# Announcement:', '', $line));
        continue;
    }

    if (strpos($line, 'playaudio.sh') === false &&
        strpos($line, 'playglobal.sh') === false &&
        strpos($line, 'polite_play.sh') === false &&
        strpos($line, 'polite_global.sh') === false) {
        continue;
    }

    $parts = preg_split('/\s+/', $line, -1, PREG_SPLIT_NO_EMPTY);
    $timeParts = array_slice($parts, 0, 5);
    // Convert DOW (5th field) to letter form for display
    if (isset($timeParts[4])) {
        $timeParts[4] = announcement_mgr_dow_to_letters($timeParts[4]);
    }
    $time = implode(" ", $timeParts);
    $command = implode(" ", array_slice($parts, 5));

    $script = '';
    $node = '';
    $file = '';

    if (preg_match('/(?:sudo\s+)?(?:\S*\/)?(playaudio\.sh|playglobal\.sh|polite_play\.sh|polite_global\.sh)\s+([0-9]+)\s+(\S+)/', $command, $matches)) {
        $script = $matches[1];
        $node = $matches[2];
        $file = basename($matches[3]);
    } elseif (preg_match('/(?:sudo\s+)?(?:\S*\/)?(playaudio\.sh|playglobal\.sh|polite_play\.sh|polite_global\.sh)\s+(\S+)/', $command, $matches)) {
        $script = $matches[1];
        $file = basename($matches[2]);
    } else {
        continue;
    }

    $file = preg_replace('/\.ul$/', '', $file);
    $scope = (strpos($script, 'global') !== false) ? 'global' : 'local';
    if (preg_match('/\[GLOBAL\]/i', $last_comment)) {
        $scope = 'global';
    } elseif (preg_match('/\[local\]/i', $last_comment)) {
        $scope = 'local';
    }
    if ($node === '' && preg_match('/\[NODE\s+([0-9]+)\]/i', $last_comment, $nm)) {
        $node = $nm[1];
    }

    $entries[] = [
        "time"   => $time,
        "file"   => $file,
        "desc"   => $last_comment ?: 'No description',
        "scope"  => $scope,
        "node"   => $node,
        "raw"    => $line,
        "script" => $script
    ];
    $last_comment = "";
}

echo json_encode($entries);
