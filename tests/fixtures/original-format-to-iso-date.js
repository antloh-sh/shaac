// Exact formatToISODate() extracted from baseline blob
// 7f696dfc4f06dab8f24cd7f5bf84827111943c31 for the negative control.
function formatToISODate(str) {
    if (!str) return null;
    // Handle DD-Mon-YYYY format
    const match = str.match(/^(\d{1,2})-(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)-(\d{4})/i);
    if (match) {
        const months = { jan:"01", feb:"02", mar:"03", apr:"04", may:"05", jun:"06", jul:"07", aug:"08", sep:"09", oct:"10", nov:"11", dec:"12" };
        return `${match[3]}-${months[match[2].toLowerCase()]}-${match[1].padStart(2,"0")}`;
    }
    // Handle Excel serial numbers (numeric strings)
    if (/^\d+$/.test(String(str).trim())) {
        const excelEpoch = new Date(1899, 11, 30);
        const d = new Date(excelEpoch.getTime() + Number(str) * 86400000);
        if (!isNaN(d)) return d.toISOString().split('T')[0];
    }
    // Handle YYYY-MM-DD or other JS-parseable formats
    const d = new Date(str);
    if (!isNaN(d)) return d.toISOString().split('T')[0];
    return null; // unparseable
}

