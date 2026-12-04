#!/usr/bin/env node

/* eslint-disable no-console,@typescript-eslint/no-var-requires */
const http = require('http');
const path = require('path');

// 调用 generate-manifest.js 生成 manifest.json
function generateManifest() {
  console.log('Generating manifest.json...');

  try {
    const generateManifestScript = path.join(
      __dirname,
      'scripts',
      'generate-manifest.js'
    );
    require(generateManifestScript);
  } catch (error) {
    console.error('❌ Error calling generate-manifest.js:', error);
    throw error;
  }
}

generateManifest();

// 直接在当前进程中启动 standalone Server（`server.js`）
require('./server.js');

function scheduleCron() {
  setTimeout(executeCronJob, 3000);
  setInterval(executeCronJob, 60 * 60 * 1000);
}

if (process.env.MOONTV_WINDOWS_PORTABLE === '1') {
  // Bind the schedule to our server, even if another application uses this port.
  process.once('moontv:windows-ready', scheduleCron);
} else {
  const targetUrl = `http://${process.env.HOSTNAME || 'localhost'}:${process.env.PORT || 3000}/login`;
  const intervalId = setInterval(() => {
    console.log(`Fetching ${targetUrl} ...`);

    const req = http.get(targetUrl, (res) => {
      res.resume();
      if (res.statusCode >= 200 && res.statusCode < 300) {
        console.log('Server is up, stop polling.');
        clearInterval(intervalId);
        scheduleCron();
      }
    });

    req.on('error', () => {});
    req.setTimeout(2000, () => req.destroy());
  }, 1000);
}

// 执行 cron 任务的函数
function executeCronJob() {
  const cronPassword = process.env.CRON_PASSWORD || 'mtvpls';
  const cronUrl = `http://${process.env.HOSTNAME || 'localhost'}:${process.env.PORT || 3000
    }/api/cron/${cronPassword}`;

  console.log(`Executing cron job: ${cronUrl}`);

  const req = http.get(cronUrl, (res) => {
    let data = '';

    res.on('data', (chunk) => {
      data += chunk;
    });

    res.on('end', () => {
      if (res.statusCode && res.statusCode >= 200 && res.statusCode < 300) {
        console.log('Cron job executed successfully:', data);
      } else {
        console.error('Cron job failed:', res.statusCode, data);
      }
    });
  });

  req.on('error', (err) => {
    console.error('Error executing cron job:', err);
  });

  req.setTimeout(30000, () => {
    console.error('Cron job timeout');
    req.destroy();
  });
}
