import { render, screen } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { beforeEach, describe, expect, it, vi } from 'vite-plus/test'
import DebugInfo from '../debug-info'

const mockCommercialCapabilities = vi.hoisted(() => ({
  externalHelp: true,
  githubPluginInstall: true,
  marketplace: true,
  marketplaceTemplates: true,
  onlinePluginUpdates: true,
}))

vi.mock('@/config', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@/config')>()),
  COMMERCIAL_CAPABILITIES: mockCommercialCapabilities,
}))

vi.mock('@/context/i18n', () => ({
  useDocLink: () => (path: string) => `https://docs.example.com${path}`,
}))

const mockDebugKey = vi.hoisted(() => ({
  data: null as null | { key: string; host: string; port: number },
  isLoading: false,
}))

vi.mock('@/service/use-plugins', () => ({
  useDebugKey: () => mockDebugKey,
}))

vi.mock('../../base/key-value-item', () => ({
  default: ({
    label,
    value,
    maskedValue,
  }: {
    label: string
    value: string
    maskedValue?: string
  }) => (
    <div data-testid={`kv-${label}`}>
      {label}:{maskedValue || value}
    </div>
  ),
}))

describe('DebugInfo', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    mockDebugKey.data = null
    mockDebugKey.isLoading = false
    mockCommercialCapabilities.externalHelp = true
  })

  it('renders nothing while the debug key is loading', () => {
    mockDebugKey.isLoading = true
    const { container } = render(<DebugInfo />)

    expect(container.innerHTML).toBe('')
  })

  it('renders a disabled trigger when debug info is unavailable', () => {
    render(<DebugInfo />)

    const trigger = screen.getByRole('button', { name: 'plugin.debugInfo.title' })
    expect(trigger).toBeDisabled()
  })

  it('opens a popover with debug metadata and masks the key when info is available', async () => {
    mockDebugKey.data = {
      host: '127.0.0.1',
      port: 5001,
      key: '12345678abcdefghijklmnopqrst87654321',
    }

    const user = userEvent.setup()
    render(<DebugInfo />)

    const trigger = screen.getByRole('button', { name: 'plugin.debugInfo.title' })
    expect(trigger).toBeEnabled()

    // Popover is closed initially — content not rendered yet
    expect(screen.queryByText('plugin.debugInfo.title')).not.toBeInTheDocument()

    await user.click(trigger)

    expect(screen.getByText('plugin.debugInfo.title')).toBeInTheDocument()
    expect(screen.getByText('plugin.debugInfo.title').closest('.w-90')).toHaveClass(
      'rounded-2xl',
      'shadow-2xl',
    )
    expect(screen.getByRole('link', { name: 'plugin.debugInfo.viewDocs' })).toHaveAttribute(
      'href',
      'https://docs.example.com/develop-plugin/features-and-specs/plugin-types/remote-debug-a-plugin',
    )
    expect(screen.getByTestId('kv-Port')).toHaveTextContent('Port:127.0.0.1:5001')
    expect(screen.getByTestId('kv-Key')).toHaveTextContent('Key:12345678********87654321')
  })

  it('hides external documentation in commercial offline mode', async () => {
    mockCommercialCapabilities.externalHelp = false
    mockDebugKey.data = {
      host: '127.0.0.1',
      port: 5001,
      key: '12345678abcdefghijklmnopqrst87654321',
    }

    const user = userEvent.setup()
    render(<DebugInfo />)
    await user.click(screen.getByRole('button', { name: 'plugin.debugInfo.title' }))

    expect(screen.queryByRole('link', { name: 'plugin.debugInfo.viewDocs' })).not.toBeInTheDocument()
    expect(screen.getByTestId('kv-Port')).toBeInTheDocument()
  })
})
