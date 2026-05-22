// Gate 3F — minimal i18n surface for CRM UI.
// English fallback only for now; Turkish pass deferred per Gate 3F decisions.
// UI components MUST use t(key) instead of hardcoding visible copy.

export const CRM_STRINGS = {
  // nav
  'nav.contacts': 'Contacts',
  'nav.customers': 'Customers',

  // common
  'common.cancel': 'Cancel',
  'common.save': 'Save',
  'common.create': 'Create',
  'common.edit': 'Edit',
  'common.delete': 'Delete',
  'common.trash': 'Move to trash',
  'common.restore': 'Restore',
  'common.loading': 'Loading…',
  'common.empty': 'Nothing here yet.',
  'common.required': 'Required',
  'common.optional': 'Optional',
  'common.unassigned': 'Unassigned',
  'common.unknown_user': 'Unknown user',
  'common.search': 'Search',
  'common.actions': 'Actions',
  'common.back': 'Back',
  'common.reason': 'Reason',
  'common.choose_reason': 'Select a reason',
  'common.success': 'Done.',
  'common.tab_active': 'Active',
  'common.tab_trash': 'Trash',

  // contact
  'contact.title': 'Contacts',
  'contact.title.solo': 'My contacts',
  'contact.new': 'New contact',
  'contact.edit': 'Edit contact',
  'contact.kind': 'Type',
  'contact.kind.person': 'Person',
  'contact.kind.company': 'Company',
  'contact.first_name': 'First name',
  'contact.last_name': 'Last name',
  'contact.company_name': 'Company name',
  'contact.primary_email': 'Email',
  'contact.primary_phone_raw': 'Phone',
  'contact.display_name': 'Display name',
  'contact.created_at': 'Created',
  'contact.detail.linked_customers': 'Linked customers',
  'contact.trash.confirm': 'Move this contact to trash?',
  'contact.restore.confirm': 'Restore this contact?',

  // customer
  'customer.title': 'Customers',
  'customer.title.solo': 'My customers',
  'customer.new_from_contact': 'New customer from contact',
  'customer.contact': 'Contact',
  'customer.status': 'Status',
  'customer.source': 'Source',
  'customer.channel': 'Channel',
  'customer.assigned_to': 'Assigned to',
  'customer.account_owner': 'Account owner',
  'customer.change_status': 'Change status',
  'customer.assign': 'Assign',
  'customer.trash.confirm': 'Move this customer to trash?',
  'customer.restore.confirm': 'Restore this customer?',
  'customer.open': 'Open',

  // errors (mapped from stable API codes)
  'error.ROW_NOT_FOUND': 'Record not found or no longer available.',
  'error.FORBIDDEN': "You don't have permission to perform this action.",
  'error.WORKSPACE_MISMATCH': 'This record belongs to a different workspace.',
  'error.CONTACT_IS_TRASHED': 'This contact is in trash. Restore it before continuing.',
  'error.CONTACT_HAS_ACTIVE_CUSTOMER':
    'This contact has an active customer and cannot be trashed.',
  'error.DUPLICATE_ACTIVE_CUSTOMER': 'An active customer already exists for this contact.',
  'error.REASON_REQUIRED': 'Please select a reason.',
  'error.INTERNAL': 'Something went wrong. Please try again.',
  'error.NO_WORKSPACE': 'No workspace available. Ask an admin to add you.',
} as const;

export type CrmKey = keyof typeof CRM_STRINGS;

export function t(key: CrmKey): string {
  return CRM_STRINGS[key];
}
