## Validate Quadlet/Systemd Services

sudo systemctl status  noc-network.service  grafana-volume.service  grafana.service  prometheus-volume.service  prometheus.service  node-exporter.service  gnmic.service  --no-pager

for svc in noc-network.service  grafana-volume.service  grafana.service  prometheus-volume.service  prometheus.service  node-exporter.service  gnmic.service 
do 
printf "%-30s " "$svc" systemctl is-active "$svc"\n
done

## Validate Running Podman Containers
sudo podman ps --format "table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}\t{{.Networks}}"

sleep 5
## Validate the NOC Podman Network
sudo podman network inspect noc


## Validate Listening Ports
sudo ss -ltnp | grep -E ':3001|:9091|:9100|:9804'


## Validate Grafana

curl -s http://192.168.3.12:3001/api/health


## Validate Prometheus

curl -s http://192.168.3.12:9091/-/ready
curl -s http://192.168.3.12:9091/-/healthy
curl -s http://192.168.3.12:9091/api/v1/targets | python3 -m json.tool

