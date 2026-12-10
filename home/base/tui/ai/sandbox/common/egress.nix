# Trusted launcher policy; never read proxy destinations from the worktree.
{
  default = ["github.com"];
  node = ["github.com" "registry.npmjs.org"];
}
