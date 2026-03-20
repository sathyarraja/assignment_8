# Assignment 8: Linux & Automation — The DevOps Data Engineer

A production-grade automation framework covering ingestion, processing, monitoring, scheduling, and alerting — all built in pure Bash.

---

## Repository Structure

```
de_assignment8/
├── setup.sh                        # One-command environment bootstrap
├── crontab                         # All scheduled jobs (Q19–Q24)
├── config/
│   ├── .env                        # Environment variables (DB, API, SMTP…)
│   └── holidays.txt                # Holiday calendar (Q22)
├── ingestion/
│   ├── backup.sh                   # Q9:  PostgreSQL backup → S3/GCS
│   ├── daily_ingest.sh             # Q19/Q22: Daily ingestion with holiday check
│   ├── incremental_load.sh         # Q20: Hourly incremental load with watermark
│   └── weekly_cleanup.sh           # Q21: Weekly archive & cleanup
├── processing/
│   ├── etl_pipeline.sh             # Q10/Q13/Q15/Q17: ETL orchestration
│   └── end_to_end_pipeline.sh      # Q28: Full E2E pipeline (5 steps)
├── monitoring/
│   ├── health_check.sh             # Q12: API/service health + auto-restart
│   ├── cron_monitor.sh             # Q23/Q24: Cron monitoring + log rotation
│   ├── process_manager.sh          # Q25/Q26/Q27: Spark mgmt, nohup, kill hanging
│   └── dashboard.sh                # Q29: Terminal UI + HTML dashboard
└── utils/
    ├── linux_fundamentals.sh       # Q1–Q8: All Part A answers
    ├── logger.sh                   # Q11: Logging with levels, rotation, colour
    └── common.sh                   # Q14/Q16/Q18: retry, email, config loader
```

---

## Quick Start

### 1. Clone / copy the repository

```bash
git clone https://github.com/yourname/de_assignment8.git
cd de_assignment8
```

### 2. Run setup

```bash
sudo bash setup.sh
```

This will:
- Install all required tools (`jq`, `parallel`, `mailutils`, `postgresql-client`, etc.)
- Create all necessary directories under `/data/` and `/var/log/de_platform/`
- Copy scripts to `/opt/etl/` with correct permissions (`755` for scripts, `640` for config)
- Create the `etl_user` system account
- Install the crontab for `etl_user`

### 3. Configure environment

```bash
cp /opt/etl/config/.env /opt/etl/config/prod.env
nano /opt/etl/config/prod.env   # fill in DB, API, SMTP credentials
```

### 4. Run the end-to-end pipeline

```bash
bash /opt/etl/processing/end_to_end_pipeline.sh
```

### 5. Watch logs

```bash
tail -f /var/log/de_platform/pipeline.log
```

---

## Part A: Linux Fundamentals (Q1–Q8)

All commands are in `utils/linux_fundamentals.sh`. Run individual questions:

```bash
bash utils/linux_fundamentals.sh q1          # File navigation
bash utils/linux_fundamentals.sh q2 /var/log # grep errors in log files
bash utils/linux_fundamentals.sh q3 data.csv # sed CSV cleaning
bash utils/linux_fundamentals.sh q4 data.csv 3  # awk column extraction
bash utils/linux_fundamentals.sh q5 /data/raw /data/archive  # compression
bash utils/linux_fundamentals.sh q6 80       # disk monitoring, alert >80%
bash utils/linux_fundamentals.sh q7 /data /opt/etl/scripts  # permissions
bash utils/linux_fundamentals.sh q8          # process monitoring
```

### Key commands reference

| Task | Command |
|------|---------|
| List with details | `ls -lhR --time-style=long-iso` |
| Find errors in logs | `grep -rci "ERROR" /var/log/*.log` |
| Top 10 error types | `grep -rh "ERROR" *.log \| sort \| uniq -c \| sort -rn \| head -10` |
| Clean CSV (sed) | `sed -e 's/"//g' -e 's/null/N\/A/g'` |
| Column sum (awk) | `awk -F',' 'NR>1{sum+=$3}END{print sum}'` |
| Compress old files | `find /data -mtime +30 -exec gzip -9 {} \;` |
| Disk usage alert | `df -h \| awk '$5+0>80{print "ALERT:",$0}'` |
| Top memory processes | `ps aux --sort=-%mem \| head -6` |

---

## Part B: Shell Scripting (Q9–Q18)

### Q9 — Database Backup
```bash
bash ingestion/backup.sh
# Backs up $DB_NAME → compressed → uploaded to $S3_BUCKET
```

### Q10 — ETL Orchestration
```bash
bash processing/etl_pipeline.sh pipeline
# Runs: ingest → validate → process → load → archive (with error handling)
```

### Q11 — Logging (source as library)
```bash
source utils/logger.sh
log_info  "Starting job" "rows=1000"
log_warn  "Slow query"   "duration_ms=4500"
log_error "DB timeout"   "host=db.prod"
step_start "Load data"
# ... do work ...
step_end "OK" "Load data"
```

### Q13 — CSV Validation
```bash
bash processing/etl_pipeline.sh validate myfile.csv 5 100
# Checks: header, row count >= 100, exactly 5 columns, no empty key cols
```

### Q14 — Retry with exponential backoff
```bash
source utils/common.sh
retry 4 curl -sf https://api.example.com/health
# Retries with delays: 1s → 2s → 4s → 8s
```

### Q15 — JSON parsing with jq
```bash
bash processing/etl_pipeline.sh json2csv /path/to/data.json /tmp/output.csv
# Extracts id, name, username, email, city, company → CSV
```

### Q17 — Parallel processing
```bash
bash processing/etl_pipeline.sh parallel /data/raw /data/output
# Processes all CSVs in /data/raw using 4 parallel workers (xargs -P4)
```

---

## Part C: Cron Jobs (Q19–Q24)

Install all jobs:
```bash
sudo crontab -u etl_user crontab
crontab -l -u etl_user   # verify
```

| Job | Schedule | Script |
|-----|----------|--------|
| Daily ingestion | `0 2 * * *` | `ingestion/daily_ingest.sh` |
| Hourly incremental | `15 * * * *` | `ingestion/incremental_load.sh` |
| Weekly cleanup | `0 0 * * 0` | `ingestion/weekly_cleanup.sh` |
| DB backup | `0 1 * * *` | `ingestion/backup.sh` |
| Cron monitor | `*/30 * * * *` | `monitoring/cron_monitor.sh check` |
| Log rotation | `0 3 * * *` | `monitoring/cron_monitor.sh rotate` |
| Kill hanging | `*/30 * * * *` | `monitoring/process_manager.sh kill-old 2` |

**Holiday skipping (Q22):** Add dates to `config/holidays.txt` in `YYYY-MM-DD` format. `daily_ingest.sh` reads this file and exits cleanly on holidays.

---

## Part D: Process Management (Q25–Q27)

### Start/Stop/Status Spark job
```bash
bash monitoring/process_manager.sh start  my_job /opt/spark/jobs/etl.jar
bash monitoring/process_manager.sh stop   my_job
bash monitoring/process_manager.sh status my_job
bash monitoring/process_manager.sh restart my_job /opt/spark/jobs/etl.jar
```

### Run long job in background (nohup)
```bash
bash monitoring/process_manager.sh bg /opt/etl/processing/heavy_job.sh arg1
# Outputs: PID, log file path, tail command
```

### Kill hanging processes (>2 hours)
```bash
# Dry run first — see what would be killed
bash monitoring/process_manager.sh kill-dry 2

# Kill all processes older than 2 hours (except root-owned)
bash monitoring/process_manager.sh kill-old 2

# Kill only spark processes older than 1 hour
bash monitoring/process_manager.sh kill-old 1 spark
```

---

## Part E: Real-World Projects (Q28–Q30)

### Q28 — End-to-End Pipeline
```bash
bash processing/end_to_end_pipeline.sh
```
Steps: API/FTP ingest → CSV validation → Spark processing → DB load → archive → email notification.

### Q29 — Monitoring Dashboard
```bash
# Live terminal UI (refreshes every 30s)
bash monitoring/dashboard.sh --terminal

# One-time terminal snapshot
bash monitoring/dashboard.sh --once

# Generate HTML report
bash monitoring/dashboard.sh --html /tmp/report.html
# Then open in browser: python3 -m http.server 8000 --directory /tmp
```

---

## Troubleshooting

### Cron job not running

```bash
# Check cron service
systemctl status cron       # Debian/Ubuntu
systemctl status crond      # RHEL/CentOS

# Check cron logs
grep CRON /var/log/syslog | tail -30
grep cron /var/log/messages | tail -30

# Verify crontab is installed
crontab -l -u etl_user

# Test script manually with cron's environment
su - etl_user -c "PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin bash /opt/etl/ingestion/daily_ingest.sh"
```

### Permission denied errors

```bash
# Re-apply permissions
sudo find /opt/etl -name "*.sh" -exec chmod 755 {} \;
sudo find /data -type d -exec chmod 750 {} \;

# Check script ownership
ls -la /opt/etl/ingestion/

# Ensure etl_user can write to log dir
sudo chown etl_user:etl_user /var/log/de_platform
```

### Database connection errors

```bash
# Test connectivity
psql -h $DB_HOST -U $DB_USER -d $DB_NAME -c "SELECT 1;"

# Check pg_hba.conf allows etl_user from this host
sudo grep etl_user /etc/postgresql/*/main/pg_hba.conf

# Try with explicit password
PGPASSWORD=yourpassword psql -h $DB_HOST -U $DB_USER -d $DB_NAME
```

### Email alerts not sending

```bash
# Test mail command
echo "Test" | mail -s "Test" you@example.com

# Check SMTP settings in config/.env
grep SMTP config/.env

# Test curl SMTP
curl --url "smtp://$SMTP_HOST:587" --ssl-reqd \
  --user "$SMTP_USER:$SMTP_PASS" \
  --mail-from "$EMAIL_SENDER" \
  --mail-rcpt "$EMAIL_RECIPIENT" \
  -T <(echo -e "Subject: test\r\n\r\ntest")
```

### jq not found

```bash
sudo apt-get install jq         # Debian/Ubuntu
sudo yum install jq             # RHEL/CentOS
brew install jq                 # macOS
```

### Spark job fails to start

```bash
# Verify SPARK_HOME
echo $SPARK_HOME
ls $SPARK_HOME/bin/spark-submit

# Check Spark master is running
$SPARK_HOME/sbin/start-master.sh

# Test with local mode (no cluster needed)
export SPARK_MASTER=local[*]
bash monitoring/process_manager.sh start test_job /opt/spark/examples/jars/spark-examples.jar
```

### Disk alert too noisy

```bash
# Raise threshold in .env
echo "DISK_ALERT_THRESHOLD=90" >> config/.env

# Or manually free space
du -sh /data/archive/* | sort -rh | head -10
rm -rf /data/archive/old_partition
```

### Log rotation not working

```bash
# Run manually
bash monitoring/cron_monitor.sh rotate /var/log/de_platform 7

# Check if gzip is available
which gzip

# Manually remove old logs
find /var/log/de_platform -name "*.log.gz" -mtime +7 -delete
```

---

## Environment Variables Reference

| Variable | Default | Description |
|----------|---------|-------------|
| `DB_HOST` | localhost | PostgreSQL host |
| `DB_PORT` | 5432 | PostgreSQL port |
| `DB_NAME` | warehouse | Database name |
| `DB_USER` | etl_user | Database user |
| `DB_PASS` | — | Database password |
| `API_BASE_URL` | — | Source API URL |
| `API_KEY` | — | API authentication key |
| `S3_BUCKET` | — | S3 path for backups |
| `EMAIL_RECIPIENT` | ops@example.com | Alert destination |
| `SMTP_HOST` | — | SMTP server hostname |
| `LOG_DIR` | /var/log/de_platform | Log file directory |
| `LOG_LEVEL` | INFO | DEBUG/INFO/WARN/ERROR |
| `PARALLEL_WORKERS` | 4 | Parallel job workers |
| `DISK_ALERT_THRESHOLD` | 80 | Disk % before alert |
| `PROCESS_MAX_AGE_HOURS` | 2 | Max process age before kill |
| `HOLIDAY_FILE` | config/holidays.txt | Holiday calendar path |

---

## Testing Without a Live Environment

Most scripts include demo/fallback modes:

```bash
# Generate sample CSV data
awk 'BEGIN{print "id,name,amount,date,status"; for(i=1;i<=100;i++) print i",Customer_"i","(int(rand()*1000)+1)".00,2024-0"(int(rand()*9)+1)"-01,active"}' > /tmp/sample.csv

# Test validation
bash processing/etl_pipeline.sh validate /tmp/sample.csv 5 50

# Test JSON parsing (uses public API)
bash processing/etl_pipeline.sh json2csv "" /tmp/users.csv

# Test parallel processing
mkdir -p /tmp/test_raw
for i in $(seq 1 10); do cp /tmp/sample.csv /tmp/test_raw/file_$i.csv; done
bash processing/etl_pipeline.sh parallel /tmp/test_raw /tmp/test_output

# Test logger
LOG_DIR=/tmp/de_logs LOG_FILE=/tmp/de_logs/test.log bash utils/logger.sh
```

---

*Assignment 8 — Data Engineering Bootcamp | Linux & Automation*
