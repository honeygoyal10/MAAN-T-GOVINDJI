# Invoice Manager — Standalone v2

## What's new in v2
- **Invoice Number Setup** moved into Masters (prefix + starting number, with a preview of the next number).
- **Invoice editing actually works now** — tap any invoice → Edit, change anything, save (it updates the same invoice, doesn't create a new one).
- **Real PDF download** — every invoice/record now has both "Share" (opens the share sheet) and "Download" (saves the PDF into `InvoiceManager/` on the device, path shown in a confirmation message), plus bulk download for a whole month or a multi-selected set.
- **Truck No. removed from invoices** — it only appears in the new Daily Record module now.
- **GST on Additional Charges** — each additional charge can optionally have GST%, which is calculated and shown separately on screen and on the PDF.
- **Invoice Field Settings** (Masters → Invoice Field Settings) — turn HSN, GST, Additional Charges, and GST-on-charges on/off; hidden fields disappear from the entry form and the PDF.
- **Billing Month** on every invoice, shown as e.g. "July 2026". The Invoices tab has a month filter (defaults to the current month, with an "All Months" option).
- **Daily Record module** (new bottom-nav tab) — item name, truck no., pcs, qty, unit (defaults to "MTS"), fully editable, with its own month filter (defaults to current month) and single/multi PDF download.

---

# Invoice Manager — Standalone v1

A new standalone Flutter Android invoicing application. It has no connection to any previous Flask, MySQL, Tally, Orderbook or Invoice PWA project.

## Features
- Company, Party and Item masters
- GSTIN, address, state/state-code and PIN
- Place of Supply
- Multiple invoice items
- MT / PCS / custom unit and decimal quantity
- HSN code
- Item-wise extra description printed below item
- Item-wise truck number
- CGST + SGST / IGST
- Multiple additional charges
- Narration and declaration
- Configurable invoice prefix, starting number and number width
- Financial year stored on invoice
- Offline SQLite database
- Invoice history, search and delete
- PDF generation and share/print
- Complete JSON backup of all masters, invoices, lines, charges and settings
- JSON restore with Merge / Replace
- GitHub Actions APK build

## Run

```bash
flutter pub get
flutter run
```

## GitHub APK

Push this project to a GitHub repository on the `main` branch. The workflow in `.github/workflows/build-apk.yml` builds `app-release.apk`. Download it from the workflow's Artifacts section.
