// Gate 3F — minimal i18n surface for CRM UI.
// English fallback only for now; Turkish pass deferred per Gate 3F decisions.
// UI components MUST use t(key) instead of hardcoding visible copy.

export const CRM_STRINGS = {
  // nav
  'nav.contacts': 'Contacts',
  'nav.customers': 'Customers',

  // common
  'common.cancel': 'Vazgeç',
  'common.save': 'Kaydet',
  'common.create': 'Oluştur',
  'common.edit': 'Düzenle',
  'common.delete': 'Sil',
  'common.trash': 'Çöp kutusuna taşı',
  'common.restore': 'Geri al',
  'common.loading': 'Yükleniyor…',
  'common.empty': 'Henüz bir şey yok.',
  'common.required': 'Zorunlu',
  'common.optional': 'İsteğe bağlı',
  'common.unassigned': 'Atanmamış',
  'common.unknown_user': 'Bilinmeyen kullanıcı',
  'common.search': 'Ara',
  'common.actions': 'İşlemler',
  'common.back': 'Geri',
  'common.reason': 'Sebep',
  'common.choose_reason': 'Sebep seçin',
  'common.success': 'Tamamlandı.',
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

  // nav (gate 4a)
  'nav.customer_requests': 'Talepler',

  // customer requests (gate 4a) — Turkish labels
  'cr.title': 'Talepler',
  'cr.new': 'Talep Oluştur',
  'cr.customer': 'Müşteri',
  'cr.customer.placeholder': 'Müşteri seçin',
  'cr.op_type': 'İşlem Tipi',
  'cr.op_type.sale': 'Satılık',
  'cr.op_type.rent': 'Kiralık',
  'cr.currency': 'Para Birimi',
  'cr.budget_max': 'Maksimum Bütçe',
  'cr.budget_min': 'Minimum Bütçe',
  'cr.min_sqm': 'Min Brüt m²',
  'cr.max_sqm': 'Maks Brüt m²',
  'cr.status': 'Talep Durumu',
  'cr.status.open': 'Aktif',
  'cr.status.paused': 'Beklemede',
  'cr.status.fulfilled': 'Karşılandı',
  'cr.status.cancelled': 'İptal Edildi',
  'cr.visibility': 'Görünürlük',
  'cr.visibility.private': 'Sadece Ben',
  'cr.visibility.workspace': 'Ekip ile Paylaş',
  'cr.empty': 'Henüz talep yok.',
  'cr.created_at': 'Oluşturulma',
  'cr.budget': 'Bütçe',
  'cr.sqm': 'Brüt m²',
  'cr.change_status': 'Durumu değiştir',
  'cr.change_visibility': 'Görünürlüğü değiştir',

  // nav (gate 4b)
  'nav.properties': 'Portföyler',

  // properties (gate 4b) — Turkish labels
  'prop.title': 'Portföyler',
  'prop.action.new': 'Yeni Portföy',
  'prop.action.edit': 'Portföyü Düzenle',
  'prop.empty': 'Henüz portföy yok.',
  'prop.change_status': 'Durumu değiştir',
  'prop.trash.confirm': 'Bu portföyü çöp kutusuna taşı?',
  'prop.field.title': 'Başlık',
  'prop.field.op_type': 'İşlem Tipi',
  'prop.field.currency': 'Para Birimi',
  'prop.field.price': 'Fiyat',
  'prop.field.gross_sqm': 'Brüt m²',
  'prop.field.net_sqm': 'Net m²',
  'prop.field.sqm': 'Brüt / Net m²',
  'prop.field.floor': 'Kat',
  'prop.field.total_floors': 'Toplam Kat',
  'prop.field.floor_label': 'Kat Açıklaması',
  'prop.field.status': 'Durum',
  'prop.field.updated': 'Güncellendi',
  'prop.op_type.sale': 'Satılık',
  'prop.op_type.rent': 'Kiralık',
  'prop.status.active': 'Aktif',
  'prop.status.passive': 'Pasif',
  'prop.status.sold': 'Satıldı',
  'prop.status.rented': 'Kiralandı',
  'prop.status.archived': 'Arşiv',
  'prop.trash.reason.user_request': 'Kullanıcı talebi',
  'prop.trash.reason.duplicate': 'Tekrar eden kayıt',
  'prop.trash.reason.mistake': 'Yanlışlıkla oluşturuldu',
  'prop.trash.reason.not_relevant': 'İlgili değil',
  'prop.trash.reason.other': 'Diğer',
} as const;

export type CrmKey = keyof typeof CRM_STRINGS;

export function t(key: CrmKey): string {
  return CRM_STRINGS[key];
}
