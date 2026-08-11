#!/bin/bash

# isaac-ros-cli's run_dev.py unconditionally passes `-e ROS_DOMAIN_ID`
# (no assignment) to the dev container, forwarding whatever's in the host
# shell. When the host shell has no ROS_DOMAIN_ID exported, this blanks the
# variable in the container instead of leaving it unset — which silently
# overrides Dockerfile.orx's `ENV ROS_DOMAIN_ID=${ROS_DOMAIN_ID:-1}` bake-in,
# dropping the dev container onto domain 0 while a plain `docker run` of the
# deploy image (no such passthrough) stays on the image's default of 1.
# Two ROS graphs on different domains can't see each other at all, even
# sharing the host network namespace. Re-assert the default here, at
# container start, so every launch path — dev container, deploy image
# `docker run`, docker exec — lands on the same domain unless the caller
# explicitly set ROS_DOMAIN_ID to something else.
export ROS_DOMAIN_ID="${ROS_DOMAIN_ID:-1}"

# Allow TCP receiving window size to be larger (10 MB).
# This is necessary for CycloneDDS <SocketReceiveBufferSize min=10 />
sysctl -w net.core.rmem_max=10485760
sysctl -w net.core.rmem_default=10485760 

# workspace-entrypoint.sh remaps the container user to the host's uid/gid on
# every start, but its own `chown ${USERNAME}:${USERNAME} /home/${USERNAME}`
# is NOT recursive. Any subdirectory created as root during the image build
# (e.g. by an apt/pip step that happens to touch ~/.config or ~/.cache) stays
# root-owned forever, even though the top-level home dir looks fine.
# Recursively fixing ownership here, on every container start, makes sure
# the runtime user can always write into its own dotdirs regardless of what
# image layer created them.
chown -R "${USERNAME}:${USERNAME}" "/home/${USERNAME}/.config" "/home/${USERNAME}/.cache" 2>/dev/null || true
