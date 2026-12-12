<?php

declare(strict_types=1);

// Loads every class of Venirescope (no Composer needed: zero dependencies).
foreach (['Mathx', 'Linalg', 'Rng', 'Court', 'Funnel', 'Disparity', 'Shapley', 'Remedy', 'Simulator', 'Analysis', 'Validation', 'TextReport', 'HtmlReport', 'Bench', 'Cli'] as $file) {
    require_once __DIR__ . "/$file.php";
}
