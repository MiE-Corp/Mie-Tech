# Mie-Tech Chat Platform Deployment

This repository provides infrastructure files and instructions for deploying an open-source live chat platform for [mie.ngo](https://mie.ngo). The setup is based on [Chatwoot](https://www.chatwoot.com/), an open-source customer engagement suite that supports multi-channel chat, shared inboxes, and automation features.

## Repository Contents

- [`chatwoot-deployment/docker-compose.yml`](chatwoot-deployment/docker-compose.yml) &mdash; docker-compose stack: the Chatwoot web app (`rails`), its background worker (`sidekiq`), PostgreSQL 16 with pgvector, and Redis.
- [`chatwoot-deployment/.env.example`](chatwoot-deployment/.env.example) &mdash; sample environment variables to copy to `.env` before deploying.
- [`chatwoot-deployment/check-stack.sh`](chatwoot-deployment/check-stack.sh) &mdash; preflight check for the compose file and your `.env` (missing services, unpinned images, placeholder secrets, open sign-up, exposed ports). Its tests run in CI on every pull request.
- [`deploy/azure-vm/`](deploy/azure-vm/) &mdash; scripts to run the stack on one Azure VM: `create-vm.sh` (run in Azure Cloud Shell), `cloud-init.yaml` (first-boot setup), and `deploy.sh` (updates and restarts Chatwoot). The **Deploy Chatwoot to VM** workflow runs `deploy.sh` over SSH when started by hand.

## Prerequisites

Before deploying Chatwoot for mie.ngo, ensure the following prerequisites are met:

1. **Server** &mdash; Ubuntu 22.04 LTS (or compatible) virtual machine with at least 2 vCPUs, 4 GB RAM, and 40 GB disk.
2. **Domain names** &mdash; DNS `A` records pointing `mie.ngo` (marketing site) and `chat.mie.ngo` (Chatwoot app) to the server's public IP.
3. **Docker tooling** &mdash; Docker Engine and Docker Compose plugin installed.
4. **Email credentials** &mdash; SMTP account capable of sending transactional email (for password resets and notifications).

## Installation Steps

1. **Clone the repository** on the server:
   ```bash
   git clone https://github.com/<your-org>/Mie-Tech.git
   cd Mie-Tech/chatwoot-deployment
   ```

2. **Install Docker and Docker Compose** (if not already installed):
   ```bash
   sudo apt update
   sudo apt install -y ca-certificates curl gnupg
   sudo install -m 0755 -d /etc/apt/keyrings
   curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
   echo \
     "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu \
     $(lsb_release -cs) stable" | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
   sudo apt update
   sudo apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
   ```

3. **Prepare environment variables**:
   ```bash
   cp .env.example .env
   nano .env
   ```
   Replace every `change_me` value. Generate secrets with `openssl rand -hex 32`. Then run the preflight check, which lists anything still missing or unsafe:
   ```bash
   ./check-stack.sh .env
   ```

4. **Launch the services**:
   ```bash
   docker compose up -d
   ```
   The `rails` service waits for PostgreSQL and Redis to be healthy, prepares the database (creating it on the first run and applying migrations after an upgrade), and serves Chatwoot on `127.0.0.1:3000`. The `sidekiq` service runs background jobs such as email, webhooks and notifications. Follow the first start with `docker compose logs -f rails`.

5. **Access the admin UI**:
   - Navigate to `https://chat.mie.ngo` (after configuring SSL) or, during testing, through an SSH tunnel (`ssh -L 3000:127.0.0.1:3000 <server>`, then `http://localhost:3000`), since the app only listens on localhost.
   - On the first visit, create the administrator account at `/installation/onboarding`. Public sign-up is off (`ENABLE_ACCOUNT_SIGNUP=false`), so invite agents from the app.
   - Create additional agents, configure inboxes, and connect channels (website live chat widget, WhatsApp, Facebook, etc.).

## Deploy on an Azure VM

This is how chat.mie.ngo runs: one Ubuntu VM with Docker, in its own Azure subscription. A `Standard_B2s` VM (2 vCPUs, 4 GB RAM) with a 64 GB disk is enough to start.

1. **Create the VM.** In the Azure portal, create the subscription and a resource group. Open [Azure Cloud Shell](https://shell.azure.com) (Bash) and run:
   ```bash
   git clone https://github.com/MiE-Corp/Mie-Tech.git
   RESOURCE_GROUP=rg-chatwoot LOCATION=eastus Mie-Tech/deploy/azure-vm/create-vm.sh
   ```
   It prints the VM's public IP. First-boot setup installs Docker, Nginx and Certbot, clones this repository to `/opt/mie-tech`, and adds a nightly database backup to `/var/backups/chatwoot`.

2. **Point DNS** for `chat.mie.ngo` at that IP (an `A` record).

3. **Fill in the settings on the VM.** Wait a few minutes for setup to finish, then:
   ```bash
   ssh azureuser@<public-ip>
   cd /opt/mie-tech/chatwoot-deployment
   cp .env.example .env
   nano .env            # replace every change_me value
   ./check-stack.sh .env
   ```

4. **Start Chatwoot:**
   ```bash
   /opt/mie-tech/deploy/azure-vm/deploy.sh
   ```

5. **Turn on HTTPS** once DNS points at the VM:
   ```bash
   sudo certbot --nginx -d chat.mie.ngo
   ```
   Then open `https://chat.mie.ngo/installation/onboarding` to create the administrator.

### Deploying updates from GitHub

The **Deploy Chatwoot to VM** workflow (Actions tab, **Run workflow**) connects to the VM over SSH and runs `deploy.sh`, which pulls `main` and restarts the stack. It never runs on push. To set it up once:

1. On the VM, create a key just for deploys and allow it to log in:
   ```bash
   ssh-keygen -t ed25519 -N "" -f ~/deploy_key -C github-deploy
   cat ~/deploy_key.pub >> ~/.ssh/authorized_keys
   cat ~/deploy_key          # copy this into VM_SSH_KEY, then delete the file
   ssh-keyscan -t ed25519 localhost | sed "s/^localhost/<public-ip>/"   # copy into VM_SSH_KNOWN_HOSTS
   rm ~/deploy_key ~/deploy_key.pub
   ```
2. In GitHub, go to **Settings > Environments**, create an environment named `production`, and add these secrets to it:

   | Secret | Value |
   | --- | --- |
   | `VM_HOST` | The VM's public IP or `chat.mie.ngo` |
   | `VM_SSH_KEY` | The private key from step 1 |
   | `VM_SSH_KNOWN_HOSTS` | The `ssh-keyscan` line from step 1 (its host name must match `VM_HOST`) |
   | `VM_USER` | Optional, defaults to `azureuser` |

   Add yourself as a required reviewer on the environment if every deploy should wait for your approval.

The nightly backups stay on the VM's disk. Copy them somewhere else as well (for example Azure Blob Storage), or turn on Azure Backup for the VM, so a lost VM doesn't take the data with it.

## Upgrading a Server That Ran the Old Stack

Earlier versions of this repository ran PostgreSQL 14. The stack now runs PostgreSQL 16 with pgvector, and PostgreSQL 16 cannot open a PostgreSQL 14 data volume: the database would fail to start and Chatwoot would wait on it forever. A fresh server needs none of this. On a server that already holds data, move it with a dump and restore **before** starting the new stack:

1. With the old stack still running, dump the database:
   ```bash
   cd Mie-Tech/chatwoot-deployment
   docker compose exec -T postgres pg_dump -U chatwoot -d chatwoot -Fc > ~/chatwoot-pg14.dump
   ls -lh ~/chatwoot-pg14.dump   # make sure it is not empty
   ```
2. Stop the old stack and set the old data volume aside, so you can roll back. Find its name with `docker volume ls` (usually `chatwoot-deployment_postgres_data`):
   ```bash
   docker compose down
   docker volume create chatwoot_pg14_backup
   docker run --rm -v chatwoot-deployment_postgres_data:/from -v chatwoot_pg14_backup:/to alpine cp -a /from/. /to/
   docker volume rm chatwoot-deployment_postgres_data
   ```
3. Update the files (`git pull`), merge the new settings from `.env.example` into your `.env`, and run `./check-stack.sh .env`.
4. Start only the database, restore the dump into it, then start everything:
   ```bash
   docker compose up -d --wait postgres
   docker compose exec -T postgres pg_restore -U chatwoot -d chatwoot --no-owner --clean --if-exists < ~/chatwoot-pg14.dump
   docker compose up -d
   docker compose logs -f rails
   ```
   `rails` then applies any newer Chatwoot migrations on top of the restored data.

To roll back, check out the previous commit, copy `chatwoot_pg14_backup` back into the `postgres_data` volume, and start the old stack. Delete the backup volume and dump once the new stack has run well for a while.

## SSL and Reverse Proxy (Recommended)

To serve Chatwoot securely from `https://chat.mie.ngo`, configure a reverse proxy with HTTPS termination. Example using Nginx and Let's Encrypt:

1. Install Nginx and Certbot:
   ```bash
   sudo apt install -y nginx certbot python3-certbot-nginx
   ```

2. Obtain certificates:
   ```bash
   sudo certbot --nginx -d chat.mie.ngo
   ```

3. Configure `/etc/nginx/sites-available/chatwoot.conf`:
   ```nginx
   server {
       server_name chat.mie.ngo;

       location / {
           proxy_pass http://127.0.0.1:3000;
           proxy_set_header Host $host;
           proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
           proxy_set_header X-Forwarded-Proto https;
       }
   }
   ```

4. Enable the site and reload Nginx:
   ```bash
   sudo ln -s /etc/nginx/sites-available/chatwoot.conf /etc/nginx/sites-enabled/
   sudo nginx -t
   sudo systemctl reload nginx
   ```

Certbot will automatically renew certificates; verify renewal by running `sudo certbot renew --dry-run`.

## Post-Installation Checklist

- [ ] Update the Chatwoot brand settings (logo, colors) for mie.ngo.
- [ ] Configure the website widget (Settings → Inboxes → Website) and embed the generated script into `mie.ngo`.
- [ ] Set up SMTP sender policies (SPF, DKIM, DMARC) for reliable email delivery.
- [ ] Create regular database backups (e.g., `pg_dump` cron job or managed backups).
- [ ] Monitor container health with tools such as Uptime Kuma or Grafana.

## Maintenance

- Moving from the old PostgreSQL 14 stack? Follow [Upgrading a Server That Ran the Old Stack](#upgrading-a-server-that-ran-the-old-stack) first.
- Chatwoot is pinned to one release with `CHATWOOT_VERSION` in `.env`. To upgrade, read the release notes, change the version, then redeploy. Migrations run when `rails` starts:
  ```bash
  docker compose pull
  docker compose up -d
  ```
- Rotate admin credentials and update `.env` regularly.
- Review Chatwoot release notes for breaking changes before upgrading.

## Support

If you encounter issues during deployment, consult the [Chatwoot documentation](https://www.chatwoot.com/docs) or open an issue in this repository with logs and reproduction steps.
