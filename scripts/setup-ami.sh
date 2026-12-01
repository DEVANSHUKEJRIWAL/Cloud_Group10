#!/usr/bin/env bash
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

echo "=== [1/7] Waiting for cloud-init and updating apt ==="
cloud-init status --wait || true
apt-get update -y
apt-get upgrade -y

echo "=== [2/7] Installing Apache2, PHP, MySQL client, stress-ng, and tools ==="
apt-get install -y \
  apache2 \
  php \
  libapache2-mod-php \
  php-mysql \
  mysql-client \
  stress-ng \
  git \
  curl \
  unzip

echo "=== [3/7] Configuring Apache2 dir.conf to prioritize index.php ==="
cat > /etc/apache2/mods-enabled/dir.conf <<'EOF'
<IfModule mod_dir.c>
    DirectoryIndex index.php index.html index.cgi index.pl index.xhtml index.htm
</IfModule>
EOF

systemctl enable apache2

echo "=== [4/7] Deploying e-commerce app from khilmanoj repo to /var/www/html ==="
rm -rf /var/www/html/*
git clone --depth 1 https://github.com/khilmanoj/818N-E_Commerce_Application.git /var/www/html
rm -rf /var/www/html/.git

echo "=== [5/7] Updating /var/www/html/includes/connect.php for external RDS config ==="
mkdir -p /etc/enpm818n

# Phase 2: bake the RDS CA bundle in so connect.php can open an SSL connection to RDS
curl -fsSL https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem -o /etc/enpm818n/rds-ca.pem
chmod 0644 /etc/enpm818n/rds-ca.pem
cat > /etc/enpm818n/db.env <<'EOF'
DB_HOST=localhost
DB_USER=root
DB_PASS=
DB_NAME=ecommerce_1
EOF
chown root:www-data /etc/enpm818n/db.env
chmod 0640 /etc/enpm818n/db.env

cat > /var/www/html/includes/connect.php <<'EOF'
<?php
$envFile = '/etc/enpm818n/db.env';
$cfg = file_exists($envFile) ? parse_ini_file($envFile) : [];
$db_host = $cfg['DB_HOST'] ?? (getenv('DB_HOST') ?: 'localhost');
$db_user = $cfg['DB_USER'] ?? (getenv('DB_USER') ?: 'root');
$db_pass = $cfg['DB_PASS'] ?? (getenv('DB_PASS') ?: '');
$db_name = $cfg['DB_NAME'] ?? (getenv('DB_NAME') ?: 'ecommerce_1');

$con = mysqli_init();
$ca = '/etc/enpm818n/rds-ca.pem';
$flags = 0;
if (file_exists($ca)) {
    mysqli_ssl_set($con, NULL, NULL, $ca, NULL, NULL);
    $flags = MYSQLI_CLIENT_SSL;
}
mysqli_real_connect($con, $db_host, $db_user, $db_pass, $db_name, 3306, NULL, $flags);
if (mysqli_connect_errno()) {
    die("Database connection failed: " . mysqli_connect_error());
}
?>
EOF

mkdir -p /var/www/html/admin/product_images /var/www/html/admin/admin_images /var/www/html/users_area/user_images
chown -R www-data:www-data /var/www/html
find /var/www/html -type d -exec chmod 755 {} \;
find /var/www/html -type f -exec chmod 644 {} \;
chmod -R 775 /var/www/html/admin/product_images /var/www/html/admin/admin_images /var/www/html/users_area/user_images

echo "=== [6/7] Installing and configuring Amazon CloudWatch Agent ==="
curl -fsSL https://amazoncloudwatch-agent.s3.amazonaws.com/ubuntu/amd64/latest/amazon-cloudwatch-agent.deb -o /tmp/amazon-cloudwatch-agent.deb
dpkg -i -E /tmp/amazon-cloudwatch-agent.deb
rm -f /tmp/amazon-cloudwatch-agent.deb

cat > /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json <<'EOF'
{
  "agent": {
    "metrics_collection_interval": 60,
    "run_as_user": "root"
  },
  "metrics": {
    "namespace": "CWAgent",
    "append_dimensions": {
      "AutoScalingGroupName": "${aws:AutoScalingGroupName}",
      "ImageId": "${aws:ImageId}",
      "InstanceId": "${aws:InstanceId}",
      "InstanceType": "${aws:InstanceType}"
    },
    "aggregation_dimensions": [
      ["AutoScalingGroupName"]
    ],
    "metrics_collected": {
      "mem": {
        "measurement": [
          "mem_used_percent"
        ]
      }
    }
  }
}
EOF

/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
  -a fetch-config \
  -m ec2 \
  -s \
  -c file:/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json

systemctl enable amazon-cloudwatch-agent
systemctl restart apache2

echo "=== [7/7] Cleaning up apt cache and verifying packages ==="
apt-get clean
php -v
apache2 -v
mysql --version
stress-ng --version
/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl -a status

echo "AMI setup completed successfully."
