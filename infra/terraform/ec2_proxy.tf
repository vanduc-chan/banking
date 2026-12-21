# ============================================================
# EC2 Reverse Proxy (t4g.nano + Elastic IP + Nginx)
# Thay thế AWS ELB cho tài khoản mới (~$3/tháng), tự động phát hiện IP các EKS Worker Nodes
# ============================================================
data "aws_ssm_parameter" "al2023_arm64" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
}

resource "aws_security_group" "proxy" {
  name        = "${local.name_prefix}-proxy-sg"
  description = "Allow HTTP/HTTPS from Internet to EC2 Reverse Proxy"
  vpc_id      = module.vpc.vpc_id

  ingress {
    description = "HTTP from Internet"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "HTTPS from Internet"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Cho phép EC2 Proxy gọi vào NodePort 30080 của NGINX Ingress trên EKS Private Nodes
resource "aws_security_group_rule" "eks_nodes_allow_proxy" {
  type                     = "ingress"
  from_port                = 30080
  to_port                  = 30080
  protocol                 = "tcp"
  security_group_id        = module.eks.node_security_group_id
  source_security_group_id = aws_security_group.proxy.id
  description              = "Allow EC2 Reverse Proxy to reach NGINX Ingress NodePort 30080"
}

# IAM Role cho EC2 Proxy đọc danh sách Private IP của EKS Nodes (tự cập nhật khi Spot node thay đổi)
resource "aws_iam_role" "proxy" {
  name = "${local.name_prefix}-ec2-proxy-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "proxy_describe_ec2" {
  name = "${local.name_prefix}-proxy-describe-ec2"
  role = aws_iam_role.proxy.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["ec2:DescribeInstances"]
      Resource = "*"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "proxy_ssm" {
  role       = aws_iam_role.proxy.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "proxy" {
  name = "${local.name_prefix}-ec2-proxy-profile"
  role = aws_iam_role.proxy.name
}

resource "aws_instance" "proxy" {
  ami                         = data.aws_ssm_parameter.al2023_arm64.value
  instance_type               = "t4g.nano"
  subnet_id                   = module.vpc.public_subnets[0]
  vpc_security_group_ids      = [aws_security_group.proxy.id]
  iam_instance_profile        = aws_iam_instance_profile.proxy.name
  associate_public_ip_address = true

  user_data = <<-EOF
    #!/bin/bash
    set -e
    # Tạo 1GB swap để dnf không bị OOM trên t4g.nano (512MB RAM)
    if [ ! -f /swapfile ]; then
      dd if=/dev/zero of=/swapfile bs=128M count=8
      chmod 600 /swapfile
      mkswap /swapfile
      swapon /swapfile
      echo '/swapfile none swap sw 0 0' >> /etc/fstab
    fi
    dnf install -y nginx

    cat <<'SCRIPT' > /usr/local/bin/update-eks-upstreams.sh
    #!/bin/bash
    IPS=$(aws ec2 describe-instances \
      --region ${var.aws_region} \
      --filters "Name=tag:eks:cluster-name,Values=${module.eks.cluster_name}" "Name=instance-state-name,Values=running" \
      --query "Reservations[].Instances[].PrivateIpAddress" \
      --output text)

    if [ -z "$IPS" ]; then
      exit 0
    fi

    {
      echo "upstream eks_ingress {"
      for ip in $IPS; do
        echo "    server $ip:30080 max_fails=3 fail_timeout=10s;"
      done
      echo "}"
    } > /etc/nginx/conf.d/00-upstream.conf

    nginx -t && systemctl reload nginx || true
    SCRIPT
    chmod +x /usr/local/bin/update-eks-upstreams.sh

    cat <<'NGINX' > /etc/nginx/conf.d/banking.conf
    map $http_upgrade $connection_upgrade {
        default upgrade;
        '' close;
    }

    server {
        listen 80 default_server;
        server_name _;

        location / {
            proxy_pass http://eks_ingress;
            proxy_http_version 1.1;
            proxy_set_header Upgrade $http_upgrade;
            proxy_set_header Connection $connection_upgrade;
            proxy_set_header Host $host;
            proxy_set_header X-Real-IP $remote_addr;
            proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
            proxy_set_header X-Forwarded-Proto $scheme;
            proxy_connect_timeout 3s;
            proxy_read_timeout 3600s;
            proxy_send_timeout 3600s;
        }
    }
    NGINX

    # Tắt server block mặc định trong nginx.conf để tránh xung đột port 80
    sed -i 's/listen       80;/listen       8088;/g; s/listen       80 default_server;/listen       8088;/g; s/listen       \[::\]:80;/listen       [::]:8088;/g; s/listen       \[::\]:80 default_server;/listen       [::]:8088;/g' /etc/nginx/nginx.conf || true

    /usr/local/bin/update-eks-upstreams.sh
    systemctl enable --now nginx

    # Tự động cập nhật IP của EKS Nodes mỗi 5 phút (hỗ trợ Spot node replacement)
    cat <<'TIMER' > /etc/systemd/system/update-eks-upstreams.service
    [Unit]
    Description=Refresh EKS Worker Node IPs for Nginx upstream

    [Service]
    Type=oneshot
    ExecStart=/usr/local/bin/update-eks-upstreams.sh
    TIMER

    cat <<'TIMER2' > /etc/systemd/system/update-eks-upstreams.timer
    [Unit]
    Description=Run update-eks-upstreams every 5 minutes

    [Timer]
    OnBootSec=1min
    OnUnitActiveSec=5min

    [Install]
    WantedBy=timers.target
    TIMER2

    systemctl daemon-reload
    systemctl enable --now update-eks-upstreams.timer
  EOF

  tags = {
    Name = "${local.name_prefix}-reverse-proxy"
  }
}

resource "aws_eip" "proxy" {
  instance = aws_instance.proxy.id
  domain   = "vpc"

  tags = {
    Name = "${local.name_prefix}-reverse-proxy-eip"
  }
}
