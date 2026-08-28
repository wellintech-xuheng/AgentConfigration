import { describe, expect, it } from 'vite-plus/test'
import { resolveCommercialCapabilities } from '../commercial-offline'

describe('resolveCommercialCapabilities', () => {
  it('keeps only local product workflows in commercial offline mode', () => {
    expect(resolveCommercialCapabilities(true)).toEqual({
      externalHelp: false,
      githubPluginInstall: false,
      marketplace: false,
      marketplaceTemplates: false,
      onlinePluginUpdates: false,
    })
  })

  it('preserves upstream behavior outside the commercial distribution', () => {
    expect(Object.values(resolveCommercialCapabilities(false))).toEqual([
      true,
      true,
      true,
      true,
      true,
    ])
  })
})
