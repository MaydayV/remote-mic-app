#!/bin/zsh

stapler_validate_with_retry() {
  local artifact="$1"
  local attempt=1
  local max_attempts=4
  while (( attempt <= max_attempts )); do
    print "Validating stapled artifact $artifact (attempt $attempt/$max_attempts)"
    if xcrun stapler validate "$artifact"; then
      return 0
    fi
    if (( attempt == max_attempts )); then
      print -u2 "stapler validation failed after $max_attempts attempts: $artifact"
      return 1
    fi
    sleep $((attempt * 15))
    ((attempt++))
  done
}
