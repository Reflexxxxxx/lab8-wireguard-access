# ЛР8 — Автоматизация управления конфигурациями распределённой серверной инфраструктуры с использованием Ansible

Вариант 5: WireGuard с разграничением сетевого доступа.

Ansible-проект разворачивает стенд из трех узлов Debian 13 arm64 в VirtualBox: шлюз `gw` и два VPN-узла `node1`, `node2`. Ansible запускается локально на рабочем компьютере с macOS и подключается по ssh к host-only адресам 192.168.56.10–12.

## Стенд

| Узел | Host-only адрес | Оверлей WireGuard | Назначение |
|---|---|---|---|
| gw | 192.168.56.10 | 10.0.8.1/24 | шлюз: WireGuard-концентратор, nftables, IP forwarding |
| node1 | 192.168.56.11 | 10.0.8.11/24 | VPN-узел, демо-сервис на TCP 9090 |
| node2 | 192.168.56.12 | 10.0.8.12/24 | VPN-узел, демо-сервис на TCP 8080 |

Топологией сети WireGuard является схема типа звезда с центром на шлюзе: у каждого VPN-узла в конфигурации ровно один участник туннеля (peer) — шлюз, для него заданы публичный ключ шлюза, внешний адрес шлюза `Endpoint 192.168.56.10:51820` и параметр `PersistentKeepalive 25`, заставляющий узел раз в 25 секунд подтверждать связь. У шлюза два peer — оба VPN-узла, и для каждого в `AllowedIPs` разрешен только его собственный адрес в оверлее, в виде /32. Пакеты между node1 и node2 физически идут через шлюз и там фильтруются правилами nftables.

Матрица доступа задается переменной `fw_matrix` в `inventory/group_vars/all/main.yml`: каждое правило описывает источник, назначение, протокол и порт. На шлюзе матрица разворачивается в цепочку `forward`; политика этой цепочки — drop, то есть отбрасывается все, что явно не разрешено правилом из матрицы. Цепочка `input` разрешает SSH только из управляющей подсети `mgmt_subnets` 192.168.56.0/24, оттуда же и UDP 51820 WireGuard, ICMP из управляющей подсети и из оверлея, а также DHCP-ответы на NAT-интерфейс шлюза.

## Состав проекта

```
ansible.cfg                  inventory, роли, коллекции, vault_password_file, вывод в yaml
requirements.yml             коллекции Galaxy с закрепленными версиями
inventory/
  hosts.yml                  все узлы: группы wireguard > vpn_gw, vpn_nodes
  group_vars/all/main.yml    общие переменные: параметры оверлея, wireguard_peers с публичными
                             ключами, fw_matrix, mgmt_subnets, ops_public_key, wireguard_gateway
  group_vars/all/vault.yml   секреты, зашифрован Ansible Vault
  host_vars/{gw,node1,node2}.yml  wireguard_address, wireguard_role, ip_forward, demo_port
playbooks/site.yml           play: baseline -> wireguard -> gateway_fw -> demo_service
roles/
  baseline/                  пользователь netops с правами sudo, пароль из Vault, SSH-ключ,
                             запрет входа root по sshd
  wireguard/                 wireguard-tools, модуль в /etc/modules-load.d, wg0.conf из Jinja2,
                             служба wg-quick@wg0, проверка поднятого туннеля
  wireguard/molecule/default/  сценарий Molecule на docker с systemd-образом debian:13 arm64
  gateway_fw/                nftables из шаблона по fw_matrix, sysctl ip_forward
  demo_service/              тестовый http.server python на demo_port, юнит labdemo.service
stand/                       Vagrantfile и provision/node.sh для трех ВМ
```

Jinja2-шаблоны: `roles/wireguard/templates/wg.conf.j2` выбирает ветку шлюза или узла по переменной `wireguard_role`, подставляет `PrivateKey` из Vault, строит блоки `[Peer]` циклом по `wireguard_my_peers` и подставляет `PresharedKey` по имени пары узлов; `roles/gateway_fw/templates/nftables.conf.j2` собирает цепочки input и forward, а правила forward — циклом по `fw_matrix`.

Файл `vault.yml` зашифрован Ansible Vault алгоритмом AES256, пароль Vault хранится в `.vault_pass.txt` и в git не попадает. В Vault лежат приватные ключи WireGuard всех трех узлов, общие симметричные ключи PresharedKey для пар gw–node1 и gw–node2, а также пароль пользователя `netops`. Публичные ключи участников и SSH-ключ `netops` лежат открыто в `main.yml`.

## Требования

- macOS или Linux на управляющем узле;
- Python 3.13 с виртуальным окружением: `ansible-core 2.22.1`, `ansible-lint 26.11.1`, `molecule 26.12.0`, `molecule-plugins[docker]`, `docker`, `passlib`, `cryptography==50.0.2`;
- коллекции из `requirements.yml`: `ansible.posix ==2.2.2`, `community.general ==14.1.0`, `community.docker ==5.4.2`;
- VirtualBox и Vagrant с боксом `debian-13-arm64`, это cloud-image debian-13 для arm64; для Molecule — Docker Desktop.

## Порядок воспроизведения

```bash
# 1. Venv и коллекции
python3.13 -m venv venv && source venv/bin/activate
pip install ansible-core ansible-lint molecule "molecule-plugins[docker]" docker passlib "cryptography==50.0.2"
ansible-galaxy collection install -r requirements.yml
(cd ~ && ansible-galaxy collection install "community.docker:==5.4.2")

# 2. Ключ для Ansible и три ВМ
ssh-keygen -t ed25519 -f ~/.ssh/lab8_ed25519 -N ""
cp ~/.ssh/lab8_ed25519.pub stand/provision/lab8_ed25519.pub
cd stand && vagrant up && cd ..
# алиасы ssh gw, node1, node2 -> lab@192.168.56.1{0,1,2} с ключом ~/.ssh/lab8_ed25519

# 3. Ключи WireGuard и PresharedKey, генерируются на шлюзе утилитой wg
ssh gw 'sudo apt-get install -y wireguard-tools && mkdir -p ~/wgkeys && cd ~/wgkeys && umask 077 && for n in gw node1 node2; do wg genkey > $n.key; wg pubkey < $n.key > $n.pub; done && for n in node1 node2; do wg genpsk > gw-$n.psk; done'
mkdir -p keys && scp 'gw:wgkeys/*' keys/ && ssh gw 'rm -rf ~/wgkeys'
chmod 600 keys/*.key keys/*.psk
ssh-keygen -t ed25519 -f keys/netops_ed25519 -N "" -C "netops@lab8"

# 4. Переменные с публичными ключами и Vault
openssl rand -base64 24 > .vault_pass.txt && chmod 600 .vault_pass.txt
# main.yml: wireguard_peers с pubkey из keys/*.pub, ops_public_key, fw_matrix, mgmt_subnets
# vault.yml: vault_wireguard_keys, vault_wireguard_psks, vault_ops_password
ansible-vault encrypt inventory/group_vars/all/vault.yml

# 5. Применение
ansible-playbook playbooks/site.yml
ansible-playbook playbooks/site.yml            # повторный запуск: changed=0
```

## Тестирование

```bash
ansible-lint
cd roles/wireguard && molecule test
```

Molecule-сценарий `default` собирает образ debian:13 arm64 с systemd и `wireguard-tools`, запускает контейнер `gw` в привилегированном режиме с `cgroupns_mode: host` и подключенным `/sys/fs/cgroup`, применяет роль с тестовыми ключами и проверяет: интерфейс `wg0` поднят, адрес 10.0.8.1/24, один peer, права `wg0.conf` 0600, служба active. Шаги idempotence и verify проходят, повторный converge дает `changed=0`.

## Функциональные проверки и сценарии

- связь в туннеле: `ssh node1 python3 -c 'import urllib.request; print(urllib.request.urlopen("http://10.0.8.12:8080/", timeout=8).read().decode())'` возвращает `demo service on node2 port 8080`;
- запрет по матрице: соединение node1 → node2:22 отбрасывается правилом по умолчанию в цепочке forward;
- идемпотентность: второй `ansible-playbook playbooks/site.yml` дает `changed=0`;
- дрейф конфигурации: правка `/etc/wireguard/wg0.conf` или `/etc/nftables.conf` на узле руками — запуск восстанавливает файл и перезапускает службу;
- остановленная служба: `systemctl stop wg-quick@wg0` на node2 — запуск поднимает ее обратно;
- изменение матрицы переменными: правка `fw_matrix`, `demo_port` или `wireguard_peers` с последующим запуском; прежнее разрешение перестает действовать, а при удалении peer шлюз отвечает node1 сообщением ICMP host-unreachable. После возврата переменных через `git checkout -- inventory/` и запуска связь восстанавливается, SSH управления из 192.168.56.0/24 все время работает.
