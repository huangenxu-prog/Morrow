# 阿里云部署准备（尚未部署）
仅新增 morrow 服务，BusX 的端口、代码、数据库和进程不动。
先运行 bash deploy/preflight.sh（只读），确认磁盘、内存和 18765 无占用，确认 SQLite >=3.35、Go、系统架构。若余量不足则不部署；CPU/内存限制是保守初值，需真机传输测试。
建议目录 /opt/morrow/bin、/opt/morrow/data、/etc/morrow、独立系统用户 morrow。部署者按服务器发行版安装 Go 和 libsqlite3 开发库，执行 cd server && go test ./... && go build -o morrow .。配置文件由管理员创建，权限 0600，内容 MORROW_DATA=/opt/morrow/data、MORROW_LISTEN=127.0.0.1:18765、MORROW_TOKEN_1 与 MORROW_TOKEN_2 两个独立随机值；如签名允许再配置 APNs。不要上传生产配置到 GitHub。
systemd 样例和 Nginx 独立站点样例必须人工核对，不执行覆盖式安装。确认实际 HTTPS 域名和证书；新增站点后 nginx -t 成功才允许 reload；不重启 BusX。健康接口 /healthz 通过不等于双端业务验收。
备份：python3 deploy/backup.py backup /opt/morrow/data /独立备份目录/唯一日期；每天执行一次，备份目录需独立磁盘或加密异地存储，权限 0700。备份采用 SQLite online backup API 加不可变媒体文件与 SHA256 清单；不保存临时定位、APNs token。没有异地存储地址及容量之前不启用定时器。不要在同一磁盘无上限累积备份。
验证：python3 deploy/backup.py verify SNAPSHOT；恢复演练：python3 deploy/backup.py restore SNAPSHOT NEW_DIRECTORY。恢复脚本拒绝覆盖已有目录。真实切换必须先停 Morrow、保留旧目录、核对所有权及密钥，再启动并验证；绝不恢复到 BusX 目录。密钥另行备份，不在数据快照内。
当前阻塞：未获得服务器容量、域名、证书、两台设备签名/推送权限的实际确认。未创建生产服务、未修改防火墙、未执行部署。
