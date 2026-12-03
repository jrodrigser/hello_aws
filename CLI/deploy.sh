#!/bin/bash
#
# Script that facilitates the launch and subsequent interaction with a AWS EC2
# instance through the AWS CLI, or that can be used as boilerplate for other
# more personalized scripts.
#
# Usage:
#
# ./deploy.sh
#
# This will launch an EC2 instance with the specified settings. Currently
# creates a key pair and security group with open SSH access and
# nothing else. 
#
# The script will create a folder called session_data_<session_name> where 
# it will store the key pair, some logs and these temporary scripts
# to facilitate interaction with the instance.
#
# - tmp_stop.sh: stops the instance
# - tmp_restart.sh: starts the instance again after stopping
# - tmp_rsync.sh: rsyncs a folder to the instance
# - tmp_rsync_back.sh: rsyncs a folder from the instance to the local machine
# - tmp_ssh.sh: SSH into the instance 
# - tmp_cleanup.sh: terminates the instance and deletes all resources locally and
# on AWS. 
#
# To get started: first make sure you have the AWS CLI installed and configured.
# Also, ensure you have 'jq' installed for JSON parsing.
# Modify the variables below as needed.
# Set critical variables carefully. 

##############################
## User-configurable variables
##############################

# AWS command
AWS_EXEC=aws

# Name of the session (will be used for prefixing resources)
SESSION_NAME=xai

# Settings for the EC2 instance
AMI_ID=ami-098ede342a5440ac0
INSTANCE_TYPE=t4g.2xlarge  # Change this to your desired instance type
VOLUME_SIZE=25  # Size in GB for the root volume

# Additional options

# If using a user data script, specify the path here
USER_DATA_FILE=

# If you use a folder to rsync to the instance, specify it here (e.g., /path/to/folder)
FOLDER_TO_RSYNC=


##############################
## Start of the script
##############################

SESSION_DIR="session_data_${SESSION_NAME}"

set -euo pipefail

mkdir -p "$SESSION_DIR"

# Check if AWS CLI is available and credentials are valid

if ! command -v "$AWS_EXEC" >/dev/null 2>&1; then
    echo "Error: aws executable not found at $AWS_EXEC"
    exit 1
fi

# Check AWS credentials

${AWS_EXEC} sts get-caller-identity >/dev/null 2>&1 || {
    echo "AWS credentials invalid or expired. Do aws login"
    exit 1
}

# Create key pair and security group if they don't exist

if ${AWS_EXEC} ec2 describe-key-pairs --key-names ${SESSION_NAME}_key >/dev/null 2>&1; then
    echo "Key exists, continue..."
    # rest of your script
else
    echo "Key not found, creating..."
    ${AWS_EXEC} ec2 create-key-pair \
        --key-name ${SESSION_NAME}_key \
        --query 'KeyMaterial' \
        --output text > "${SESSION_DIR}/${SESSION_NAME}_key.pem"

    chmod 600 "${SESSION_DIR}/${SESSION_NAME}_key.pem"
fi

# Security group

if ${AWS_EXEC} ec2 describe-security-groups \
    --group-names "${SESSION_NAME}_SG" \
    >/dev/null 2>&1; then
    echo "Security group exists, continue..."
else
    ${AWS_EXEC} ec2 create-security-group \
    --group-name ${SESSION_NAME}_SG \
    --description "Security group for ${SESSION_NAME}"
fi

SG_ID=$(${AWS_EXEC} ec2 describe-security-groups \
    --group-names "${SESSION_NAME}_SG" \
    --query "SecurityGroups[0].GroupId" \
    --output text)

echo "Security Group ID: $SG_ID"

# Authorize ingress for ssh 
if ${AWS_EXEC} ec2 authorize-security-group-ingress \
    --group-id $SG_ID \
    --protocol tcp \
    --port 22 \
    --cidr 0.0.0.0/0 >/dev/null 2>&1; then
    echo "SSH ingress rule created"
else
    echo "SSH ingress rule already exists or failed to create"
fi  

# If USER_DATA_FILE is set, use it; otherwise, 
# create a simple user data script that does nothing.
if [ -n "$USER_DATA_FILE" ]; then
    echo "Using user data from $USER_DATA_FILE"
else
    cat > user_data.sh <<EOF
#!/bin/bash
echo "No user data provided. Doing nothing."
EOF
    USER_DATA_FILE=user_data.sh
fi

# Launch (with default storage)
${AWS_EXEC} ec2 run-instances \
    --image-id $AMI_ID \
    --count 1 \
    --instance-type ${INSTANCE_TYPE} \
    --key-name ${SESSION_NAME}_key \
    --security-group-ids $SG_ID \
    --block-device-mappings '[
      {
        "DeviceName": "/dev/sda1",
        "Ebs": {
          "VolumeSize": '"$VOLUME_SIZE"',
          "VolumeType": "gp3",
          "DeleteOnTermination": true
        }
      }
    ]' \
    --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${SESSION_NAME}}]" \
    --user-data file://${USER_DATA_FILE} > "${SESSION_DIR}/session_${SESSION_NAME}.log"

# Get IP address
PUBLIC_IP=$(${AWS_EXEC} ec2 describe-instances \
    --filters "Name=tag:Name,Values=${SESSION_NAME}" \
    --query "Reservations[0].Instances[0].PublicIpAddress" \
    --output text)
PUBLIC_IP=$(echo "$PUBLIC_IP" | tr -d '[:space:]')

echo $PUBLIC_IP
INSTANCE_ID=$(jq -r '.Instances[0].InstanceId' "${SESSION_DIR}/session_${SESSION_NAME}.log")
echo $INSTANCE_ID

# Wait until the instance is running
${AWS_EXEC} ec2 wait instance-running --instance-ids $INSTANCE_ID

echo "Instance is running."

${AWS_EXEC} ec2 wait instance-status-ok --instance-ids $INSTANCE_ID
echo "Instance status is OK."

echo "You can now SSH into the instance using:"
echo "ssh -i ${SESSION_DIR}/${SESSION_NAME}_key.pem ubuntu@${PUBLIC_IP}"
echo "or calling session_data_${SESSION_NAME}/tmp_ssh.sh"

# Create scripts to stop and start this instance again.
cat > "${SESSION_DIR}/tmp_stop.sh" <<EOF
#!/bin/bash
set -euo pipefail
"${AWS_EXEC}" ec2 stop-instances --instance-ids "${INSTANCE_ID}"
"${AWS_EXEC}" ec2 wait instance-stopped --instance-ids "${INSTANCE_ID}"
echo "Instance ${INSTANCE_ID} is stopped."
EOF

chmod +x "${SESSION_DIR}/tmp_stop.sh"

# Restart means start again after stopping, rather than reboot a running instance.
cat > "${SESSION_DIR}/tmp_restart.sh" <<EOF
#!/bin/bash
set -euo pipefail
"${AWS_EXEC}" ec2 start-instances --instance-ids "${INSTANCE_ID}"
"${AWS_EXEC}" ec2 wait instance-running --instance-ids "${INSTANCE_ID}"
"${AWS_EXEC}" ec2 wait instance-status-ok --instance-ids "${INSTANCE_ID}"
echo "Instance ${INSTANCE_ID} is running and its status is OK."
# The public IP can change after stopping and starting.
PUBLIC_IP=\$("${AWS_EXEC}" ec2 describe-instances \\
    --instance-ids "${INSTANCE_ID}" \\
    --query 'Reservations[0].Instances[0].PublicIpAddress' \\
    --output text)
echo "ssh -i ${SESSION_DIR}/${SESSION_NAME}_key.pem ubuntu@\${PUBLIC_IP}"
EOF

chmod +x "${SESSION_DIR}/tmp_restart.sh"
echo "Created tmp_stop.sh and tmp_restart.sh for instance ${INSTANCE_ID}."

# Create a script to rsync a folder to the instance if FOLDER_TO_RSYNC is set
if [ -n "$FOLDER_TO_RSYNC" ]; then
    cat > "${SESSION_DIR}/tmp_rsync.sh" <<EOF
#!/bin/bash
set -euo pipefail
PUBLIC_IP=\$("${AWS_EXEC}" ec2 describe-instances \\
    --instance-ids "${INSTANCE_ID}" \\
    --query 'Reservations[0].Instances[0].PublicIpAddress' \\
    --output text)
rsync -avz --exclude='.*' -e "ssh -i ${SESSION_DIR}/${SESSION_NAME}_key.pem" ${FOLDER_TO_RSYNC} ubuntu@\${PUBLIC_IP}:~/
EOF
    chmod +x "${SESSION_DIR}/tmp_rsync.sh"
    echo "Created tmp_rsync.sh for instance ${INSTANCE_ID}."
fi

# Now write a script to do the rsync in the reverse direction (from instance to local machine) if FOLDER_TO_RSYNC is set
if [ -n "$FOLDER_TO_RSYNC" ]; then
    cat > "${SESSION_DIR}/tmp_rsync_back.sh" <<EOF
#!/bin/bash
set -euo pipefail
PUBLIC_IP=\$("${AWS_EXEC}" ec2 describe-instances \\
    --instance-ids "${INSTANCE_ID}" \\
    --query 'Reservations[0].Instances[0].PublicIpAddress' \\
    --output text)
rsync -avz --exclude='.*' -e "ssh -i ${SESSION_DIR}/${SESSION_NAME}_key.pem" ubuntu@\${PUBLIC_IP}:~/$(basename ${FOLDER_TO_RSYNC}) "$(dirname "${FOLDER_TO_RSYNC}")"
EOF
    chmod +x "${SESSION_DIR}/tmp_rsync_back.sh"
    echo "Created tmp_rsync_back.sh for instance ${INSTANCE_ID}."
fi

# Create a script to SSH into the instance
cat > "${SESSION_DIR}/tmp_ssh.sh" <<EOF
#!/bin/bash
set -euo pipefail
PUBLIC_IP=\$("${AWS_EXEC}" ec2 describe-instances \\
    --instance-ids "${INSTANCE_ID}" \\
    --query 'Reservations[0].Instances[0].PublicIpAddress' \\
    --output text)
ssh -i ${SESSION_DIR}/${SESSION_NAME}_key.pem ubuntu@\${PUBLIC_IP}
EOF
chmod +x "${SESSION_DIR}/tmp_ssh.sh"

# Create a script to get the public IP of the instance
cat > "${SESSION_DIR}/tmp_get_ip.sh" <<EOF
#!/bin/bash
set -euo pipefail
PUBLIC_IP=\$("${AWS_EXEC}" ec2 describe-instances \\
    --instance-ids "${INSTANCE_ID}" \\
    --query 'Reservations[0].Instances[0].PublicIpAddress' \\
    --output text)
echo "Public IP of instance ${INSTANCE_ID}: \${PUBLIC_IP}"
EOF
chmod +x "${SESSION_DIR}/tmp_get_ip.sh"

# Create a cleanup script
cat > "${SESSION_DIR}/tmp_cleanup.sh" <<EOF
#!/bin/bash
set -e
${AWS_EXEC} ec2 terminate-instances --instance-ids $INSTANCE_ID
${AWS_EXEC} ec2 wait instance-terminated --instance-ids $INSTANCE_ID
echo "Instance terminated."
${AWS_EXEC} ec2 delete-security-group --group-id $SG_ID
echo "Security group deleted."
${AWS_EXEC} ec2 delete-key-pair --key-name ${SESSION_NAME}_key
rm -f "${SESSION_DIR}/${SESSION_NAME}_key.pem"
echo "Key pair deleted."
rm -f user_data.sh
echo "User data script deleted."
rm -f "${SESSION_DIR}/session_${SESSION_NAME}.log"
echo "Deleted session_${SESSION_NAME}.log."
rm -f "${SESSION_DIR}/tmp_stop.sh" "${SESSION_DIR}/tmp_restart.sh" "${SESSION_DIR}/tmp_cleanup.sh" "${SESSION_DIR}/tmp_rsync.sh" "${SESSION_DIR}/tmp_rsync_back.sh" "${SESSION_DIR}/tmp_ssh.sh" "${SESSION_DIR}/tmp_get_ip.sh"
rm -d "${SESSION_DIR}"
echo "Deleted temporary scripts."
echo "Cleanup complete."
EOF

chmod +x "${SESSION_DIR}/tmp_cleanup.sh"
