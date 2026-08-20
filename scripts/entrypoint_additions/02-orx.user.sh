#!/bin/bash

# Check that the PROJECT_NAME variable is set correctly.
echo "
# Check that the project name has been set
if [ -n \"\${PROJECT_NAME:-}\" ]; then
  if [ \"\${PROJECT_NAME}\" = \"project\" ]; then
    echo -e \"\e[01;33mWARNING: \e[00;33mPROJECT_NAME is set to default value 'project'\e[0m\"
  else
    echo -e \"Running environment for \e[01m\${PROJECT_NAME}\e[0m\"
  fi
else
  echo -e \"\e[01;31mERROR: \e[00;31mPROJECT_NAME is not set\e[0m\"
fi" >> ~/.bashrc

# If this is an xterm, set the title to PROJECT_NAME and the prompt 
# to user@host:dir$ (PROJECT_NAME)
echo "
# Make the container's project more visible by replacing the USER in the prompt 
# with the project name
case \"\$TERM\" in
xterm*|rxvt*)
    debian_chroot=\"\${PROJECT_NAME}\"
    PS1=\"\${PS1}\[\e]0;\${PROJECT_NAME}\a\]\"
    ;;
*)
    ;;
esac" >> ~/.bashrc

# Echo the template version.
echo "
# Check that the project name has been set
if [ -n \"\${TEMPLATE_VERSION:-}\" ]; then
  echo -e \"\e[2mRunning container with TEMPLATE_VERSION \${TEMPLATE_VERSION}\e[0m\"
else
  echo -e \"\e[01;31mERROR: \e[00;31mTEMPLATE_VERSION is not set\e[0m\"
fi" >> ~/.bashrc

# Source ROS 
echo "
# Source ROS underlay and workspace
source /opt/ros/\${ROS_DISTRO:-jazzy}/setup.bash 2>/dev/null || true
source /workspaces/isaac_ros-dev/install/setup.bash 2>/dev/null || true
" >> ~/.bashrc

# fix rosdep permissions 
rosdep fix-permissions