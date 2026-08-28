import type { SearchParams } from 'nuqs'
import Marketplace from '@/app/components/plugins/marketplace'
import MarketplaceInstallPermissionProvider from '@/app/components/plugins/marketplace/marketplace-install-permission-provider'
import { COMMERCIAL_OFFLINE_MODE } from '@/config'
import { redirect } from '@/next/navigation'

type MarketplacePageProps = {
  searchParams?: Promise<SearchParams>
}

const MarketplacePage = ({ searchParams }: MarketplacePageProps) => {
  if (COMMERCIAL_OFFLINE_MODE) redirect('/integrations/model-provider')

  return (
    <div
      id="marketplace-container"
      className="flex h-full min-h-0 flex-col overflow-y-auto bg-background-default-subtle pr-1"
    >
      <MarketplaceInstallPermissionProvider>
        <Marketplace searchParams={searchParams} isMarketplacePlatform showInstallButton />
      </MarketplaceInstallPermissionProvider>
    </div>
  )
}

export default MarketplacePage
