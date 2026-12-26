// Zero-dependency Acceptance Report generator (Markdown, JSON, and multi-sheet .xlsx).
// Combines compile diagnostics, HMI checks, and simulation assertions into deliverables
// with no Excel, Word, Python, or PowerShell 7 dependency.

import fs from 'node:fs';
import path from 'node:path';
import { writeXlsxFile } from './xlsx-writer.mjs';

export function buildAcceptanceSummary({
  projectName = 'UnnamedProject',
  generatedAt = new Date().toISOString(),
  checks = [],
  compile = null,
  simResults = [],
  notes = [],
} = {}) {
  const passedChecks = checks.filter((c) => c.passed).length;
  const simTotal = simResults.reduce((n, r) => n + (r.total || 0), 0);
  const simFailed = simResults.reduce((n, r) => n + (r.failedCount || 0), 0);
  const compileErrors = compile ? Number(compile.errorCount || 0) : 0;
  const overallPass =
    checks.every((c) => c.passed) &&
    compileErrors === 0 &&
    simFailed === 0;

  return {
    projectName,
    generatedAt,
    overallPass,
    checksPassed: passedChecks,
    checksTotal: checks.length,
    compileErrors,
    compileWarnings: compile ? Number(compile.warningCount || 0) : 0,
    simAssertionsPassed: simTotal - simFailed,
    simAssertionsTotal: simTotal,
    checks,
    simResults,
    notes,
  };
}

export function renderAcceptanceMarkdown(summary) {
  const lines = [
    `# Acceptance Report — ${summary.projectName}`,
    '',
    `- Generated: \`${summary.generatedAt}\``,
    `- Overall verdict: **${summary.overallPass ? 'PASS' : 'FAIL'}**`,
    `- Static checks: **${summary.checksPassed}/${summary.checksTotal}**`,
    `- Compile diagnostics: **${summary.compileErrors}** error(s), **${summary.compileWarnings}** warning(s)`,
    `- Simulation assertions: **${summary.simAssertionsPassed}/${summary.simAssertionsTotal}**`,
    '',
    '## Checks',
    '| Check | Status | Detail |',
    '| --- | --- | --- |',
    ...summary.checks.map((c) => `| ${c.name} | ${c.passed ? 'PASS' : 'FAIL'} | ${c.detail || ''} |`),
  ];

  if (summary.simResults.length > 0) {
    lines.push(
      '',
      '## Simulation Assertions',
      '| Case | Tag | Op | Expected | Actual | Result |',
      '| --- | --- | --- | --- | --- | --- |',
    );
    for (const r of summary.simResults) {
      for (const d of r.details || []) {
        lines.push(`| ${r.caseName} | \`${d.tag}\` | \`${d.op}\` | \`${JSON.stringify(d.expected)}\` | \`${d.missing ? '(missing)' : JSON.stringify(d.actual)}\` | ${d.passed ? 'PASS' : 'FAIL'} |`);
      }
    }
  }

  if (summary.notes.length > 0) {
    lines.push('', '## Notes / Manual Follow-ups', ...summary.notes.map((n) => `- ${n}`));
  }
  return lines.join('\n') + '\n';
}

export function writeAcceptanceBundle(outDir, summaryInput) {
  fs.mkdirSync(outDir, { recursive: true });
  const summary = summaryInput.overallPass !== undefined ? summaryInput : buildAcceptanceSummary(summaryInput);
  const mdPath = path.join(outDir, 'acceptance-report.md');
  const jsonPath = path.join(outDir, 'acceptance-summary.json');
  const xlsxPath = path.join(outDir, 'acceptance-report.xlsx');

  fs.writeFileSync(mdPath, renderAcceptanceMarkdown(summary), 'utf8');
  fs.writeFileSync(jsonPath, JSON.stringify(summary, null, 2), 'utf8');

  const sheets = [
    {
      name: 'Summary',
      rows: [
        ['Field', 'Value'],
        ['Project', summary.projectName],
        ['GeneratedAt', summary.generatedAt],
        ['Overall', summary.overallPass ? 'PASS' : 'FAIL'],
        ['ChecksPassed', `${summary.checksPassed}/${summary.checksTotal}`],
        ['CompileErrors', summary.compileErrors],
        ['CompileWarnings', summary.compileWarnings],
        ['SimPassed', `${summary.simAssertionsPassed}/${summary.simAssertionsTotal}`],
      ],
    },
    {
      name: 'Checks',
      rows: [
        ['Check', 'Status', 'Detail'],
        ...summary.checks.map((c) => [c.name, c.passed ? 'PASS' : 'FAIL', c.detail || '']),
      ],
    },
    {
      name: 'SimAssertions',
      rows: [
        ['Case', 'Tag', 'Op', 'Expected', 'Actual', 'Status'],
        ...summary.simResults.flatMap((r) =>
          (r.details || []).map((d) => [
            r.caseName,
            d.tag,
            d.op,
            JSON.stringify(d.expected),
            d.missing ? '(missing)' : JSON.stringify(d.actual),
            d.passed ? 'PASS' : 'FAIL',
          ])
        ),
      ],
    },
  ];
  writeXlsxFile(xlsxPath, sheets);

  return { outDir, overallPass: summary.overallPass, files: { mdPath, jsonPath, xlsxPath } };
}
