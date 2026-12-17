# The release image: the pinned core image, which is ubuntu:24.04 underneath
# (hard rule 7), plus the production plugin phars, the built zones, the world
# index and the pit files. deploy/release-image.sh builds it and names the tag.
# The tag is its own argument and its default names a tag that does not exist,
# so a build that is not given the pinned image fails instead of taking whatever
# local-pocketmine-mp was built last.
ARG CORE_REPO=local-pocketmine-mp
ARG CORE_TAG=pin-required
FROM ${CORE_REPO}:${CORE_TAG}

# The base declares /data and /plugins as VOLUMEs, and a mount or a reused
# volume there hides or outlives what the image holds, so the phars live
# outside both. start-release.sh builds the instance's roster from this path
# and passes it to PocketMine, which makes the image tag decide which build
# runs; core's start-pocketmine hard-codes --plugins=/plugins and is not used.
# The runtime user pocketmine owns neither the phars, the configs, the start
# script nor their directories under /opt/riftal, so it can replace none of
# them: a replacement would survive a restart in the container's writable layer
# and the tag would stop deciding which build runs. PocketMine loads a copy of
# the roster that this user can write; start-release.sh makes a new one from
# /opt/riftal on every boot, so a change to a copy reaches no later boot.
# deploy/release-image.sh packs each layer below into its own tar, ordered by how
# rarely it changes: the levels, the resource packs, the feedback worker, the
# plugins, the scripts the image starts and the plugin configs. A tar names
# root as owner, 0755 on every directory including the ones above the layer's
# own, and one fixed modification time, so neither the umask nor the clock of
# whoever builds the image reaches a layer, and a layer whose files did not
# change keeps its digest from one release to the next.
# /etc/riftal holds the world index, the pit files and every built zone, and
# /opt/riftal/boot the scripts start-release.sh runs, level-args.sh, the
# digest list it checks the index and each zone's manifest against and the
# healthcheck's ping, under the same ownership. /opt/riftal/feedback-worker
# holds the feedback worker's script and its vendor/, again owned by root. The
# image's command never starts it: the worker runs only where a service names
# its command, and it reads its phar from /opt/riftal/plugins.
ADD levels.tar /
ADD resource-packs.tar /
ADD feedback-worker.tar /
ADD plugins.tar /
ADD scripts.tar /
ADD plugin-data.tar /
USER pocketmine

# The values images/compose.yaml gives the dev stack's instances, carried by
# the image so a release service needs no healthcheck of its own. A container
# boot-gate.sh has parked answers no ping and reads unhealthy. A hung main
# thread still answers the ping, from RakLib's thread, but stops the heartbeat
# RiftalHeartbeat.php writes, and reads unhealthy too.
HEALTHCHECK --interval=30s --timeout=10s --retries=3 --start-period=180s \
 CMD ["php", "/opt/riftal/boot/raknet-ping.php"]

CMD ["/opt/riftal/start-release.sh"]
