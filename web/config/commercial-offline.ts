export type CommercialCapabilities = Readonly<{
  externalHelp: boolean
  githubPluginInstall: boolean
  marketplace: boolean
  marketplaceTemplates: boolean
  onlinePluginUpdates: boolean
}>

export const resolveCommercialCapabilities = (offline: boolean): CommercialCapabilities => ({
  externalHelp: !offline,
  githubPluginInstall: !offline,
  marketplace: !offline,
  marketplaceTemplates: !offline,
  onlinePluginUpdates: !offline,
})
