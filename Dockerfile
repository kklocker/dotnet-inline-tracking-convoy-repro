ARG DOTNET_SDK_TAG=10.0
FROM mcr.microsoft.com/dotnet/sdk:${DOTNET_SDK_TAG}
# PowerShell runs the shared A/B driver script (the 'PowerShell' dotnet tool has no Linux build).
ARG PWSH_VERSION=7.7.1
RUN mkdir -p /opt/pwsh \
 && curl -sSL "https://github.com/PowerShell/PowerShell/releases/download/v${PWSH_VERSION}/powershell-${PWSH_VERSION}-linux-x64.tar.gz" | tar -xz -C /opt/pwsh \
 && chmod +x /opt/pwsh/pwsh \
 && ln -s /opt/pwsh/pwsh /usr/local/bin/pwsh
ENV DOTNET_CLI_TELEMETRY_OPTOUT=1 \
    DOTNET_NOLOGO=1
WORKDIR /repo
COPY global.json Directory.Build.props Directory.Packages.props InlineTrackingConvoy.slnx ./
COPY src ./src
COPY scripts ./scripts
RUN dotnet build src/InlineTrackingConvoy -c Release --nologo -v q
# Results are written to /repo/results; mount a host folder there to keep them.
ENTRYPOINT ["pwsh", "-NoProfile", "-File", "scripts/run-ab.ps1"]
