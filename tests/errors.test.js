const { test } = require('node:test');
const assert = require('node:assert/strict');
const { sanitizeErrorMessage } = require('../src/errors');

test('sanitizeErrorMessage extracts inner message from PowerShell and Electron IPC wrappers', () => {
  const raw = [
    "Error invoking remote method 'contrast': Error: Exception calling \"Run\" with \"3\" argument(s): \"Contrast read failed: DDC/CI invalid message length (0xC0262589)\"",
    'At C:\\Users\\rhaito\\AppData\\Local\\Programs\\monitron\\resources\\app\\scripts\\windows-volume.ps1:124 char:1',
    '+ [MonitorVolume]::Run($Operation, $Feature, $Value)',
    '+ ~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~',
    '    + CategoryInfo          : NotSpecified: (:) [], ParentContainsErrorRecordException',
    '    + FullyQualifiedErrorId : Exception'
  ].join('\n');

  assert.equal(
    sanitizeErrorMessage(raw),
    'Contrast read failed: DDC/CI invalid message length (0xC0262589)'
  );
});

test('sanitizeErrorMessage strips Electron IPC prefix from clean backend errors', () => {
  const err = new Error("Error invoking remote method 'brightness': Error: Brightness read failed: DDC/CI I2C bus busy (0xC0262582)");
  assert.equal(
    sanitizeErrorMessage(err),
    'Brightness read failed: DDC/CI I2C bus busy (0xC0262582)'
  );
});

test('sanitizeErrorMessage strips PowerShell At/CategoryInfo traces from script throws', () => {
  const raw = 'The active display is not identified as an LG monitor.\r\nAt C:\\monitron\\scripts\\windows-volume.ps1:17 char:21\r\n+ throw ...\r\n+ CategoryInfo : OperationStopped';
  assert.equal(
    sanitizeErrorMessage(raw),
    'The active display is not identified as an LG monitor.'
  );
});

test('sanitizeErrorMessage preserves clean messages and falls back on empty inputs', () => {
  assert.equal(sanitizeErrorMessage('VCP feature unsupported'), 'VCP feature unsupported');
  assert.equal(sanitizeErrorMessage(''), 'The display did not respond.');
  assert.equal(sanitizeErrorMessage(null, 'Custom fallback'), 'Custom fallback');
  assert.equal(sanitizeErrorMessage(undefined, 'Custom fallback'), 'Custom fallback');
});
