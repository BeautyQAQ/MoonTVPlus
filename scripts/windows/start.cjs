const { randomBytes } = require('node:crypto');
const { mkdirSync, readFileSync, writeFileSync } = require('node:fs');
const path = require('node:path');

const dataDirectory = path.resolve(__dirname, '..', 'data');
const settingsFile = path.join(dataDirectory, 'settings.json');
const downloadDirectory = path.join(dataDirectory, 'downloads');

function loadSettings() {
  const initialSettings = {
    username: 'admin',
    password: randomBytes(18).toString('base64url'),
  };

  try {
    writeFileSync(settingsFile, `${JSON.stringify(initialSettings, null, 2)}\n`, {
      flag: 'wx',
      mode: 0o600,
    });
    if (process.env.MOONTV_WINDOWS_NO_BROWSER !== '1') {
      console.log(`首次登录账号：${initialSettings.username}`);
      console.log(`首次登录密码：${initialSettings.password}`);
    }
    return initialSettings;
  } catch (error) {
    if (error.code !== 'EEXIST') throw error;
  }

  // Some Windows text editors save UTF-8 with a byte order mark.
  const text = readFileSync(settingsFile, 'utf8').replace(/^\uFEFF/, '');
  const settings = JSON.parse(text);
  if (
    !settings ||
    typeof settings.username !== 'string' ||
    !settings.username.trim() ||
    typeof settings.password !== 'string' ||
    !settings.password.trim()
  ) {
    throw new Error(`请在 ${settingsFile} 中填写有效的 username 和 password。`);
  }
  return settings;
}

try {
  const { config: nextConfig } = require('./.next/required-server-files.json');
  mkdirSync(downloadDirectory, { recursive: true });
  const settings = loadSettings();

  process.chdir(__dirname);
  Object.assign(process.env, {
    NODE_ENV: 'production',
    HOSTNAME: '127.0.0.1',
    MOONTV_WINDOWS_PORTABLE: '1',
    // Use the build's config even when extracted inside a Next.js project.
    __NEXT_PRIVATE_STANDALONE_CONFIG: JSON.stringify(nextConfig),
    NEXT_PUBLIC_STORAGE_TYPE: 'd1',
    SQLITE_DB_PATH: path.join(dataDirectory, 'moontv.db'),
    OFFLINE_DOWNLOAD_DIR: downloadDirectory,
    USERNAME: settings.username,
    PASSWORD: settings.password,
  });

  require('./start.js');
} catch (error) {
  console.error('MoonTVPlus 无法启动：');
  console.error(error);
  process.exitCode = 1;
}
