<?php

declare(strict_types=1);

// Static checks with PHP's own tokenizer (no downloads): every file parses,
// declares strict types, and calls none of the dangerous functions.
$forbidden = ['eval', 'exec', 'shell_exec', 'system', 'passthru', 'popen', 'proc_open', 'pcntl_exec',
    'unserialize', 'assert', 'create_function', 'extract', 'parse_str', 'mail', 'putenv', 'curl_exec',
    'fsockopen', 'file_get_contents', 'include', 'require', 'include_once', 'require_once', 'header'];
$allowedRequire = ['bin/venirescope', 'src/autoload.php', 'tests/run.php'];
$allowedRead = ['tests/run.php', 'tests/lint.php'];
$root = dirname(__DIR__);
$files = array_merge(glob("$root/src/*.php") ?: [], glob("$root/tests/*.php") ?: [], ["$root/bin/venirescope"]);
$problems = 0;
foreach ($files as $file) {
    $rel = substr($file, strlen($root) + 1);
    $code = (string) file_get_contents($file);
    try {
        $tokens = token_get_all($code, TOKEN_PARSE);
    } catch (ParseError $e) {
        echo "$rel: parse error: {$e->getMessage()}\n";
        ++$problems;
        continue;
    }
    if (!str_contains($code, 'declare(strict_types=1);')) {
        echo "$rel: missing declare(strict_types=1)\n";
        ++$problems;
    }
    foreach ($tokens as $i => $t) {
        if (!is_array($t)) {
            continue;
        }
        $name = strtolower($t[1]);
        $isCall = $t[0] === T_STRING && in_array($name, $forbidden, true);
        $isInclude = in_array($t[0], [T_INCLUDE, T_INCLUDE_ONCE, T_REQUIRE, T_REQUIRE_ONCE, T_EVAL], true);
        if (!$isCall && !$isInclude) {
            continue;
        }
        if ($isInclude && $t[0] !== T_EVAL && in_array($rel, $allowedRequire, true)) {
            continue;
        }
        if ($name === 'file_get_contents' && in_array($rel, $allowedRead, true)) {
            continue;
        }
        // A method or a name inside a string is not a call to the function.
        $k = $i - 1;
        while ($k >= 0 && is_array($tokens[$k]) && in_array($tokens[$k][0], [T_WHITESPACE, T_COMMENT, T_DOC_COMMENT], true)) {
            --$k;
        }
        $prev = $tokens[$k] ?? null;
        if ($isCall && is_array($prev) && in_array($prev[0], [T_OBJECT_OPERATOR, T_DOUBLE_COLON, T_FUNCTION, T_NULLSAFE_OBJECT_OPERATOR], true)) {
            continue;
        }
        echo "$rel:{$t[2]}: uses $name\n";
        ++$problems;
    }
}
echo count($files) . " files checked, $problems problems\n";
exit($problems === 0 ? 0 : 1);
