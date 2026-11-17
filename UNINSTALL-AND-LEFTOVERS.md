# Programs and leftovers - 1.5.1

1. Refresh **Installed Programs**. Mirrored copies of the same registration merge into one row. Different versions, install locations and user scopes remain separate; the **Installed for** column explains scope.
2. Type any part of a program name/publisher in the labeled search box. Click any column header to toggle ascending/descending order. Size uses actual byte metadata and version sorting treats 2.10 as newer than 2.9.
3. **Show review recommendations** filters items with evidence to review: older coinstalled versions, distinct installations and sampled inactivity. Shared runtimes/SDKs/drivers receive dependency advice.
4. Usage begins as unknown. The application records processes observed while scans run; it cannot reconstruct historical usage or prove an unobserved app was unused. The default inactivity-review threshold is 90 days in Maintenance-Settings.json.
5. **Check available updates** optionally runs a read-only WinGet query after confirmation. It may contact the public source, has a 90-second timeout, and does not install/update/uninstall or accept agreements automatically. Read the report rather than treating an installed version's age as proof it is obsolete.
6. Review and launch one registered uninstaller. Identity/location is saved before vendor code runs. Complete its wizard. The next scan checks known recorded installation paths, exact app/publisher folders under AppData/ProgramData, and exact app-specific registry keys.
7. In **Temp Files and Leftovers**, inspect retained data. Tick individual folders or supported user registry keys yourself; bulk selection includes only temporary/shortcut files. **Review removal** lists every action and path.
8. Files/folders go to Recycle Bin; registry keys cannot. Supported HKCU keys get a verified backup under History/Registry-Backups in the per-user data folder (`%LOCALAPPDATA%\CDriveSpaceAnalyzer`) before removal. **Restore registry backup** restores an absent key, never overwrites a current key.
9. **Keep selected item** persists your decision across scans. **Reset keep decisions** changes preferences only; rescan afterward.
10. For older uninstalls, enter the exact former name. Unverified name-only folders and machine/shared/system registry keys remain inspection-only.

The scanner does not promise to find every related item anywhere on disk. Portable apps, shared content and data outside recorded scopes cannot be attributed reliably. Vendor child-process handoffs or Windows Settings removal may require a manual refresh. All actions require explicit review; recommendations never uninstall automatically.

Recycled data still uses disk space until you empty Recycle Bin separately. Registry backups contain local app values/subkeys, not full system-state/permissions backups. Keep backups private. Reports and backups remain local; release ZIPs exclude them.

References: [Microsoft uninstall registrations](https://learn.microsoft.com/en-us/windows/win32/msi/uninstall-registry-key), [msiexec](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/msiexec), [WinGet available-update list](https://learn.microsoft.com/en-us/windows/package-manager/winget/list), [RegistryKey API](https://learn.microsoft.com/en-us/dotnet/api/microsoft.win32.registrykey?view=netframework-4.8).
