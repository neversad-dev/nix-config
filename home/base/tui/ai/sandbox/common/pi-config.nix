{themeEnabled ? true}: {
  settings =
    {
      defaultProvider = "openrouter";
      defaultModel = "openrouter/auto";
    }
    // (
      if themeEnabled
      then {theme = "catppuccin-mocha";}
      else {}
    );

  sandboxModels.providers.openrouter = {
    baseUrl = "http://127.0.0.1:8080/api/v1";
    apiKey = "sandbox-dummy";
  };

  sandboxContext = ''
    Work in /workspace. The project is writable. Network access depends on the
    launch egress mode (none, allowlist, or all); do not assume internet access.
    Do not expect host tools, credentials, or integrations.
  '';
}
