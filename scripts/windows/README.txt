MoonTVPlus Windows 便携版（x64）

1. 完整解压 ZIP 到可写目录，双击 MoonTVPlus.exe。
2. 默认浏览器会打开 http://127.0.0.1:3000。
3. 用启动窗口显示的账号和密码登录，进入管理后台添加播放源。
4. 关闭启动窗口即可停止服务。

忘记密码时可以查看 data/settings.json。配置、SQLite 数据库和下载都在
data 目录下。升级时先关闭程序，再把 data 目录移到新版解压目录。

如果端口 3000 已被占用，可在解压目录的 PowerShell 窗口运行以下两行。
    $env:PORT = '3001'
    .\MoonTVPlus.exe
