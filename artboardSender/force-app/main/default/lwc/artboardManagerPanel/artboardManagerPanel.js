import { LightningElement, api, wire, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { refreshApex } from '@salesforce/apex';
import { updateRecord } from 'lightning/uiRecordApi';

import getArtboardsForOpportunity from '@salesforce/apex/ArtboardManagerController.getArtboardsForOpportunity';
import getOpportunityProducts     from '@salesforce/apex/ArtboardManagerController.getOpportunityProducts';
import createArtboard             from '@salesforce/apex/ArtboardManagerController.createArtboard';
import createArtboardsFromProducts from '@salesforce/apex/ArtboardManagerController.createArtboardsFromProducts';
import cancelArtboard             from '@salesforce/apex/ArtboardManagerController.cancelArtboard';
import resetArtboardForRevision   from '@salesforce/apex/ArtboardManagerController.resetArtboardForRevision';
import getCommentHistory          from '@salesforce/apex/ArtboardManagerController.getCommentHistory';
import getActiveReviewUrl         from '@salesforce/apex/ArtboardManagerController.getActiveReviewUrl';
import dropArtboard               from '@salesforce/apex/ArtboardManagerController.dropArtboard';
import restoreArtboard            from '@salesforce/apex/ArtboardManagerController.restoreArtboard';

import OPPORTUNITY_REVIEW_STATUS from '@salesforce/schema/Opportunity.Artboard_Review_Status__c';

// Status → badge CSS class
const STATUS_CLASS_MAP = {
    'Draft'             : 'slds-theme_default',
    'Pending Review'    : 'slds-theme_warning',
    'Changes Requested' : 'slds-theme_error',
    'Approved'          : 'slds-theme_success',
    'Cancelled'         : 'slds-theme_shade',
    'Dropped'           : 'slds-theme_shade'
};

export default class ArtboardManagerPanel extends LightningElement {

    @api recordId; // Opportunity Id

    @track artboards        = [];
    @track isLoading        = false;
    @track errorMessage     = null;
    @track activeReviewUrl  = null;

    // Add modal state
    @track showAddModal           = false;
    @track productOptions         = [];
    @track isLoadingProducts      = false;
    @track showManualEntry        = false;
    @track newArtboardProductCode = '';
    @track newArtboardEndUserId   = null;
    @track newArtboardNotes       = '';
    @track isCreating             = false;

    // Comments modal state
    @track showCommentsModal = false;
    @track commentHistory    = [];

    _wiredArtboardsResult;
    _wiredReviewUrlResult;

    // ─── Wire ─────────────────────────────────────────────────────────────────

    @wire(getArtboardsForOpportunity, { opportunityId: '$recordId' })
    wiredArtboards(result) {
        this._wiredArtboardsResult = result;
        if (result.data) {
            this.artboards = result.data.map(ab => ({
                ...ab,
                statusClass         : STATUS_CLASS_MAP[ab.status] || '',
                isChangesRequested  : ab.status === 'Changes Requested',
                isFileAvailable     : ab.fileStatus === 'available',
                isFileMissing       : ab.fileStatus === 'missing' && !ab.fileDownloadUrl,
                isFileLinked        : ab.fileStatus === 'linked'
            }));
            this.errorMessage = null;
        } else if (result.error) {
            this.errorMessage = 'Failed to load artboards.';
            console.error(result.error);
        }
    }

    @wire(getActiveReviewUrl, { opportunityId: '$recordId' })
    wiredReviewUrl(result) {
        this._wiredReviewUrlResult = result;
        if (result.data) {
            this.activeReviewUrl = result.data;
        }
    }

    // ─── Computed Properties ──────────────────────────────────────────────────

    get isEmpty() {
        return !this.isLoading && (!this.artboards || this.artboards.length === 0);
    }

    get isSendDisabled() {
        // Enable "Send for Review" only if there are eligible artboards
        // AND all eligible artboards have a file (linked or available via integration)
        const eligible = this.artboards.filter(
            ab => ab.status === 'Draft' || ab.status === 'Changes Requested'
        );
        if (eligible.length === 0) return true;
        const allHaveFiles = eligible.every(
            ab => ab.fileDownloadUrl || ab.isFileAvailable
        );
        return !allHaveFiles;
    }

    get missingFileCount() {
        return this.artboards.filter(ab => ab.isFileMissing).length;
    }

    // ─── Add Artboard Modal ───────────────────────────────────────────────────

    async handleAddArtboard() {
        this.productOptions         = [];
        this.showManualEntry        = false;
        this.newArtboardProductCode = '';
        this.newArtboardEndUserId   = null;
        this.newArtboardNotes       = '';
        this.showAddModal           = true;
        this.isLoadingProducts      = true;
        try {
            const products = await getOpportunityProducts({ opportunityId: this.recordId });
            this.productOptions = (products || []).map(p => ({
                ...p,
                selected  : false,
                disabled  : p.alreadyAdded,
                qtyLabel  : p.quantity != null ? 'Qty ' + p.quantity : ''
            }));
        } catch (error) {
            console.error('Failed to load opportunity products:', error);
            this.productOptions = [];
        } finally {
            this.isLoadingProducts = false;
        }
    }

    closeAddModal() {
        this.showAddModal = false;
    }

    get hasAvailableProducts() {
        return this.productOptions.some(p => !p.alreadyAdded);
    }

    get allAvailableSelected() {
        const available = this.productOptions.filter(p => !p.alreadyAdded);
        return available.length > 0 && available.every(p => p.selected);
    }

    get selectedCount() {
        return this.productOptions.filter(p => p.selected).length;
    }

    get createButtonLabel() {
        if (this.showManualEntry) return 'Create Artboard';
        const n = this.selectedCount;
        return n > 1 ? `Create ${n} Artboards` : 'Create Artboard';
    }

    get isCreateDisabled() {
        if (this.isCreating) return true;
        if (this.showManualEntry) return !this.newArtboardProductCode?.trim();
        return this.selectedCount === 0;
    }

    handleProductToggle(event) {
        const code = event.target.dataset.code;
        const checked = event.target.checked;
        this.productOptions = this.productOptions.map(p =>
            p.productCode === code ? { ...p, selected: checked } : p
        );
    }

    handleSelectAll(event) {
        const checked = event.target.checked;
        this.productOptions = this.productOptions.map(p =>
            p.alreadyAdded ? p : { ...p, selected: checked }
        );
    }

    toggleManualEntry() {
        this.showManualEntry = !this.showManualEntry;
    }

    handleProductCodeChange(event) {
        this.newArtboardProductCode = event.target.value;
    }

    handleEndUserChange(event) {
        this.newArtboardEndUserId = event.detail.recordId;
    }

    handleNotesChange(event) {
        this.newArtboardNotes = event.target.value;
    }

    async handleCreateArtboard() {
        this.isCreating = true;
        try {
            if (this.showManualEntry) {
                if (!this.newArtboardProductCode?.trim()) {
                    this.dispatchEvent(new ShowToastEvent({
                        title   : 'Missing Product Code',
                        message : 'Please enter the product code (e.g. C26-A1B2C).',
                        variant : 'warning'
                    }));
                    return;
                }
                await createArtboard({
                    opportunityId : this.recordId,
                    productCode   : this.newArtboardProductCode.trim(),
                    endUserId     : this.newArtboardEndUserId,
                    internalNotes : this.newArtboardNotes
                });
                this.dispatchEvent(new ShowToastEvent({
                    title   : 'Artboard Created',
                    message : this.newArtboardProductCode.trim().toUpperCase() + ' added.',
                    variant : 'success'
                }));
            } else {
                const codes = this.productOptions.filter(p => p.selected).map(p => p.productCode);
                if (codes.length === 0) {
                    this.dispatchEvent(new ShowToastEvent({
                        title   : 'Select Products',
                        message : 'Select at least one product to create artboards for.',
                        variant : 'warning'
                    }));
                    return;
                }
                const created = await createArtboardsFromProducts({
                    opportunityId : this.recordId,
                    productCodes  : codes,
                    endUserId     : this.newArtboardEndUserId,
                    internalNotes : this.newArtboardNotes
                });
                this.dispatchEvent(new ShowToastEvent({
                    title   : created === 1 ? 'Artboard Created' : 'Artboards Created',
                    message : created + ' artboard' + (created === 1 ? '' : 's') + ' added. Upload the JPG file' + (created === 1 ? '' : 's') + ' to continue.',
                    variant : 'success'
                }));
            }
            this.showAddModal = false;
            await refreshApex(this._wiredArtboardsResult);
        } catch (error) {
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Error',
                message : error.body?.message || 'Failed to create artboard.',
                variant : 'error'
            }));
        } finally {
            this.isCreating = false;
        }
    }

    handleImageError(event) {
        // Hide broken image and show a placeholder instead
        event.target.style.display = 'none';
    }

    // ─── Start Review ─────────────────────────────────────────────────────────

    async handleStartReview() {
        this.isLoading = true;
        try {
            await updateRecord({
                fields: {
                    Id: this.recordId,
                    [OPPORTUNITY_REVIEW_STATUS.fieldApiName]: 'Ready to Send'
                }
            });
            await refreshApex(this._wiredArtboardsResult);
            await refreshApex(this._wiredReviewUrlResult);
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Review Link Ready',
                message : 'Copy the review link below and share it with the distributor.',
                variant : 'success'
            }));
        } catch (error) {
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Error',
                message : error.body?.message || 'Failed to start review.',
                variant : 'error'
            }));
        } finally {
            this.isLoading = false;
        }
    }

    // ─── Copy Review Link ─────────────────────────────────────────────────────

    handleCopyLink() {
        navigator.clipboard.writeText(this.activeReviewUrl).then(() => {
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Copied',
                message : 'Review link copied to clipboard.',
                variant : 'success'
            }));
        });
    }

    // ─── Actions Menu ─────────────────────────────────────────────────────────

    async handleMenuSelect(event) {
        const action    = event.detail.value;
        const artboardId = event.target.dataset.id;

        switch (action) {
            case 'viewComments':
                await this.loadCommentHistory(artboardId);
                break;
            case 'resetRevision':
                await this.resetForRevision(artboardId);
                break;
            case 'drop':
                await this.dropArtboardById(artboardId);
                break;
            case 'restore':
                await this.restoreArtboardById(artboardId);
                break;
            case 'cancel':
                await this.cancelArtboardById(artboardId);
                break;
        }
    }

    async loadCommentHistory(artboardId) {
        try {
            this.commentHistory = await getCommentHistory({ artboardId });
            this.showCommentsModal = true;
        } catch (error) {
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Error',
                message : 'Failed to load comment history.',
                variant : 'error'
            }));
        }
    }

    closeCommentsModal() {
        this.showCommentsModal = false;
        this.commentHistory = [];
    }

    async resetForRevision(artboardId) {
        try {
            await resetArtboardForRevision({ artboardId });
            await refreshApex(this._wiredArtboardsResult);
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Ready for Upload',
                message : 'Artboard reset to Draft. Upload the revised file.',
                variant : 'success'
            }));
        } catch (error) {
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Error',
                message : error.body?.message || 'Failed to reset artboard.',
                variant : 'error'
            }));
        }
    }

    async cancelArtboardById(artboardId) {
        const confirmed = window.confirm('Are you sure you want to cancel this artboard?');
        if (!confirmed) return;
        try {
            await cancelArtboard({ artboardId });
            await refreshApex(this._wiredArtboardsResult);
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Cancelled',
                message : 'Artboard has been cancelled.',
                variant : 'warning'
            }));
        } catch (error) {
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Error',
                message : error.body?.message || 'Failed to cancel artboard.',
                variant : 'error'
            }));
        }
    }

    // ─── Drop / Restore ───────────────────────────────────────────────────────

    async dropArtboardById(artboardId) {
        const confirmed = window.confirm('Drop this style? It will be removed from the active review. You can restore it later.');
        if (!confirmed) return;
        try {
            await dropArtboard({ artboardId });
            await refreshApex(this._wiredArtboardsResult);
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Style Dropped',
                message : 'Artboard marked as Dropped.',
                variant : 'warning'
            }));
        } catch (error) {
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Error',
                message : error.body?.message || 'Failed to drop artboard.',
                variant : 'error'
            }));
        }
    }

    async restoreArtboardById(artboardId) {
        try {
            await restoreArtboard({ artboardId });
            await refreshApex(this._wiredArtboardsResult);
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Style Restored',
                message : 'Artboard restored to Draft.',
                variant : 'success'
            }));
        } catch (error) {
            this.dispatchEvent(new ShowToastEvent({
                title   : 'Error',
                message : error.body?.message || 'Failed to restore artboard.',
                variant : 'error'
            }));
        }
    }
}
