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
# /opt/riftal on every boot, so a change to a copy reaches no later boot. The
# file modes are set in the build context by deploy/release-image.sh, and the
# directory modes are set here so the umask of whoever built the image does not
# decide them.
# /etc/riftal holds the world index, the pit files and every built zone, and
# /opt/riftal/boot the scripts start-release.sh runs, level-args.sh,
# dev-plugins.sh, the digest list it checks the index and each zone's manifest against and the
# healthcheck's ping, under the same ownership. /opt/riftal/feedback-worker
# holds the feedback worker's script and its vendor/, again owned by root. The
# image's command never starts it: the worker runs only where a service names
# its command, and it reads its phar from /opt/riftal/plugins.
COPY --chown=0:0 plugins/ /opt/riftal/plugins/
COPY --chown=0:0 plugin_data/ /opt/riftal/plugin_data/
COPY --chown=0:0 resource_packs/ /opt/riftal/resource_packs/
COPY --chown=0:0 start-release.sh /opt/riftal/start-release.sh
COPY --chown=0:0 boot/ /opt/riftal/boot/
COPY --chown=0:0 feedback-worker/ /opt/riftal/feedback-worker/
COPY --chown=0:0 etc/ /etc/riftal/
USER root
RUN chmod 0755 /opt/riftal /opt/riftal/plugins /opt/riftal/plugin_data /opt/riftal/plugin_data/* /opt/riftal/resource_packs \
 && find /etc/riftal /opt/riftal/boot /opt/riftal/feedback-worker -type d -exec chmod 0755 {} +
USER pocketmine

# The values images/compose.yaml gives the dev stack's instances, carried by
# the image so a release service needs no healthcheck of its own. A container
# boot-gate.sh has parked answers no ping and reads unhealthy. A hung main
# thread still answers the ping, from RakLib's thread, but stops the heartbeat
# RiftalHeartbeat.php writes, and reads unhealthy too.
HEALTHCHECK --interval=30s --timeout=10s --retries=3 --start-period=180s \
 CMD ["php", "/opt/riftal/boot/raknet-ping.php"]

CMD ["/opt/riftal/start-release.sh"]
